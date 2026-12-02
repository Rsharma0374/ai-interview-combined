import Foundation
import Observation

public typealias LiveTranscriberFactory = @MainActor (AudioSource, AppSettings) -> LiveTranscriber?

public enum DefaultTranscribers {
    /// Builds the real capture → transcription pipeline for a source.
    @MainActor
    public static func make(_ source: AudioSource, settings: AppSettings) -> LiveTranscriber? {
        let locale = Locale(identifier: settings.speechLocaleIdentifier)
        switch source {
        case .typedOnly:
            return nil
        case .microphone:
            return AudioTranscriptionPipeline(
                source: .microphone,
                capture: MicrophoneCaptureService(),
                transcriber: SpeechTranscriptionService(source: .microphone, locale: locale, allowServerRecognition: settings.allowCloudSpeech)
            )
        case .systemAudio:
            return AudioTranscriptionPipeline(
                source: .systemAudio,
                capture: SystemAudioCaptureService(),
                transcriber: SpeechTranscriptionService(source: .systemAudio, locale: locale, allowServerRecognition: settings.allowCloudSpeech)
            )
        case .simulated:
            return SimulatedTranscriber()
        }
    }
}

/// Result of handing a detected question to the session.
public enum QuestionIntake: Equatable, Sendable {
    case pendingReview(UUID)
    case answering(UUID)
    case duplicate
}

/// Owns the live session: start/pause/stop, capture lifecycle, transcript, question review,
/// and answer generation. Answers are generated one at a time from a FIFO queue so questions
/// arriving from audio and screen at once never overlap. All state mutations happen on the main actor.
@MainActor
@Observable
public final class SessionViewModel {
    public var context = InterviewContext() { didSet { if context != oldValue { onDetailsChange?(context, audioSource) } } }
    public var audioSource: AudioSource = .typedOnly { didSet { if audioSource != oldValue { onDetailsChange?(context, audioSource) } } }
    /// Called when the Setup details or the input change (used to save them for next time).
    @ObservationIgnored public var onDetailsChange: (@MainActor (InterviewContext, AudioSource) -> Void)?
    public var typedQuestion = ""
    public var errorMessage: String?

    public private(set) var state: SessionState = .idle
    public private(set) var transcript: [TranscriptSegment] = []
    public private(set) var livePartial: String?
    /// Newest first.
    public private(set) var suggestions: [Suggestion] = []
    /// Detected questions awaiting review (Review Before Answering mode). Oldest first.
    public private(set) var pendingQuestions: [PendingQuestion] = []
    /// Non-nil only while audio is actually being captured. Drives the capture indicators.
    public private(set) var activeCaptureSource: TranscriptSource?
    public private(set) var recognitionDescription: String?
    public private(set) var isStartingCapture = false

    @ObservationIgnored public let settings: AppSettings
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let transcriberFactory: LiveTranscriberFactory
    @ObservationIgnored private let aiServiceFactory: @MainActor () throws -> AIResponseService
    @ObservationIgnored private var transcriber: LiveTranscriber?
    @ObservationIgnored private var captureGeneration = 0
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamingID: UUID?
    @ObservationIgnored private var queuedImages: [UUID: AIImage] = [:]
    @ObservationIgnored private var deduplicator = QuestionDeduplicator()
    @ObservationIgnored private var startedAt: Date?

    public init(settings: AppSettings,
                history: HistoryStore,
                transcriberFactory: LiveTranscriberFactory? = nil,
                aiServiceFactory: (@MainActor () throws -> AIResponseService)? = nil) {
        self.settings = settings
        self.history = history
        self.transcriberFactory = transcriberFactory ?? { DefaultTranscribers.make($0, settings: $1) }
        self.aiServiceFactory = aiServiceFactory ?? { [settings] in try settings.makeAIService() }
    }

    // MARK: Derived state

    public var isMicrophoneActive: Bool { activeCaptureSource == .microphone }
    public var isSystemAudioActive: Bool { activeCaptureSource == .systemAudio }
    public var isCapturing: Bool { activeCaptureSource != nil }
    public var hasContent: Bool { !transcript.isEmpty || !suggestions.isEmpty }
    public var canStop: Bool { state == .running || state == .paused || (state == .idle && hasContent) }
    public var streamingCount: Int { suggestions.filter { $0.status.isStreaming }.count }
    public var queuedCount: Int { suggestions.filter { $0.status == .queued }.count }

    public var generationStatusText: String {
        switch (streamingCount, queuedCount) {
        case (0, 0): return "Idle"
        case (_, 0): return "Generating answer"
        default: return "Generating answer · \(queuedCount) queued"
        }
    }

    // MARK: Session controls

    /// Starts a new session, or resumes a paused one.
    public func start() {
        guard state != .running else { return }
        if state == .stopped { clearContent() }
        if startedAt == nil { startedAt = Date() }
        errorMessage = nil
        state = .running
        startCapture()
    }

    /// Pauses: capture stops immediately; queued and in-flight answers finish.
    public func pause() {
        guard state == .running else { return }
        state = .paused
        stopCapture()
    }

    /// Ends the session: capture stops, answers are cancelled, and the session is added to history.
    public func stop() {
        guard canStop else { return }
        stopCapture()
        cancelAllAnswers()
        pendingQuestions.removeAll()
        state = .stopped
        if let startedAt, hasContent {
            history.add(SessionRecord(kind: .live, startedAt: startedAt, endedAt: Date(), interviewType: context.type,
                                      transcript: transcript, suggestions: suggestions))
        }
        startedAt = nil
    }

    /// Clears the current transcript and suggestions without saving them.
    public func discardSession() {
        stopCapture()
        cancelAllAnswers()
        clearContent()
        startedAt = nil
        state = .idle
    }

    // MARK: Questions

    /// Typed questions are explicit, so they are answered immediately (no duplicate filter).
    public func submitTypedQuestion() {
        let question = typedQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        typedQuestion = ""
        beginContentIfNeeded()
        transcript.append(TranscriptSegment(text: question, source: .typed, isQuestion: true))
        deduplicator.register(question)
        enqueueAnswer(for: question, source: .typed)
    }

    /// Entry point for automatically detected questions (audio or screen). Applies the duplicate
    /// filter, then either queues the question for review or answers it, per `mode`.
    @discardableResult
    public func questionDetected(_ text: String, source: TranscriptSource, image: AIImage? = nil, mode: AnswerMode) -> QuestionIntake {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, deduplicator.register(question) else { return .duplicate }
        beginContentIfNeeded()
        switch mode {
        case .review:
            let pending = PendingQuestion(text: question, source: source, image: image)
            pendingQuestions.append(pending)
            return .pendingReview(pending.id)
        case .auto:
            guard let id = enqueueAnswer(for: question, source: source, image: image) else { return .duplicate }
            return .answering(id)
        }
    }

    public func updatePendingQuestion(_ id: UUID, text: String) {
        guard let index = pendingQuestions.firstIndex(where: { $0.id == id }) else { return }
        pendingQuestions[index].text = text
    }

    public func answerPendingQuestion(_ id: UUID) {
        guard let index = pendingQuestions.firstIndex(where: { $0.id == id }) else { return }
        let pending = pendingQuestions.remove(at: index)
        let text = pending.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        deduplicator.register(text) // the edited wording also blocks later repeats
        enqueueAnswer(for: text, source: pending.source, image: pending.image)
    }

    public func dismissPendingQuestion(_ id: UUID) {
        pendingQuestions.removeAll { $0.id == id }
    }

    /// Transcript correction: fixes recognition errors in a final segment.
    public func updateSegment(_ id: UUID, text: String) {
        guard let index = transcript.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        transcript[index].text = trimmed
        transcript[index].isQuestion = QuestionDetector.isQuestion(trimmed) || transcript[index].isQuestion
    }

    /// Manually asks for an answer for an existing transcript line (e.g. a missed or corrected question).
    public func suggest(forSegment id: UUID) {
        guard let index = transcript.firstIndex(where: { $0.id == id }) else { return }
        transcript[index].isQuestion = true
        deduplicator.register(transcript[index].text)
        enqueueAnswer(for: transcript[index].text, source: transcript[index].source)
    }

    /// Kept for callers that request an answer directly.
    public func requestSuggestion(for question: String) {
        enqueueAnswer(for: question, source: .typed)
    }

    /// Adds an answer to the generation queue. Ignores a question identical to one already queued
    /// or generating (e.g. double clicks). Returns the suggestion id, or nil if ignored.
    @discardableResult
    func enqueueAnswer(for question: String, source: TranscriptSource, image: AIImage? = nil) -> UUID? {
        let normalized = QuestionDeduplicator.normalize(question)
        if suggestions.contains(where: { $0.status.isActive && QuestionDeduplicator.normalize($0.question) == normalized }) {
            return nil
        }
        let category = QuestionDetector.category(for: question, sessionType: context.type)
        let suggestion = Suggestion(question: question, category: category, status: .queued, source: source,
                                    providerLabel: settings.providerStatusText)
        suggestions.insert(suggestion, at: 0)
        if let image { queuedImages[suggestion.id] = image }
        processQueue()
        return suggestion.id
    }

    public func cancelSuggestion(_ id: UUID) {
        guard let index = suggestions.firstIndex(where: { $0.id == id }) else { return }
        if suggestions[index].status == .queued {
            suggestions[index].status = .cancelled
            queuedImages[id] = nil
        } else if streamingID == id {
            streamTask?.cancel()
        }
    }

    public func retrySuggestion(_ id: UUID) {
        guard let old = suggestions.first(where: { $0.id == id }) else { return }
        deleteSuggestion(id)
        enqueueAnswer(for: old.question, source: old.source)
    }

    public func deleteSuggestion(_ id: UUID) {
        if streamingID == id { streamTask?.cancel() }
        queuedImages[id] = nil
        suggestions.removeAll { $0.id == id }
    }

    public func clearTranscript() { transcript.removeAll(); livePartial = nil }

    // MARK: Answer queue

    private func processQueue() {
        guard streamingID == nil,
              let next = suggestions.last(where: { $0.status == .queued }) else { return } // oldest first
        let id = next.id
        let image = queuedImages.removeValue(forKey: id)

        let service: AIResponseService
        do {
            service = try aiServiceFactory()
        } catch {
            update(id) { $0.status = .failed(error.localizedDescription) }
            processQueue()
            return
        }

        // Screenshots only go to image-capable models, and only with the user's consent.
        let sendImage = image != nil && settings.allowScreenshotUpload && settings.currentModelSupportsImages
        let recent = transcript.suffix(8).map { "\($0.source.label): \($0.text)" }.joined(separator: "\n")
        let request = PromptBuilder.answerSuggestion(question: next.question, category: next.category, context: context,
                                                     recentTranscript: recent, source: next.source,
                                                     images: sendImage ? [image!] : [], style: settings.answerStyle)
        update(id) {
            $0.status = .streaming
            $0.providerLabel = self.settings.providerStatusText
            $0.includedScreenshot = sendImage
        }
        streamingID = id

        streamTask = Task { [weak self] in
            do {
                for try await chunk in service.stream(request) {
                    self?.update(id) { $0.text += chunk }
                }
                let cancelled = Task.isCancelled
                self?.update(id) { $0.status = cancelled ? .cancelled : .complete }
            } catch let error as AIServiceError {
                self?.update(id) {
                    if case .refusal = error { $0.text = "" } // discard partial output on a refusal
                    $0.status = .failed(error.localizedDescription)
                }
            } catch is CancellationError {
                self?.update(id) { $0.status = .cancelled }
            } catch {
                self?.update(id) { $0.status = .failed(error.localizedDescription) }
            }
            guard let self else { return }
            if self.streamingID == id {
                self.streamingID = nil
                self.streamTask = nil
                self.processQueue()
            }
        }
    }

    private func cancelAllAnswers() {
        streamTask?.cancel()
        streamTask = nil
        streamingID = nil
        queuedImages.removeAll()
        for index in suggestions.indices where suggestions[index].status.isActive {
            suggestions[index].status = .cancelled
        }
    }

    // MARK: Capture lifecycle

    private func startCapture() {
        guard let transcriber = transcriberFactory(audioSource, settings) else { return }
        captureGeneration += 1
        let generation = captureGeneration
        self.transcriber = transcriber
        isStartingCapture = true

        Task { [weak self] in
            do {
                let updates = try await transcriber.start()
                guard let self, generation == self.captureGeneration, self.state == .running else {
                    transcriber.stop() // paused/stopped while permissions were being requested
                    return
                }
                self.isStartingCapture = false
                self.activeCaptureSource = transcriber.source
                self.recognitionDescription = transcriber.recognitionDescription
                for try await update in updates {
                    self.handle(update)
                }
                if generation == self.captureGeneration { self.captureEnded() }
            } catch {
                transcriber.stop()
                guard let self, generation == self.captureGeneration else { return }
                self.captureEnded()
                self.errorMessage = (error.localizedDescription) + " Typed questions still work."
            }
        }
    }

    private func stopCapture() {
        captureGeneration += 1
        transcriber?.stop() // synchronous: audio stops before this returns
        transcriber = nil
        captureEnded()
    }

    private func captureEnded() {
        transcriber = nil
        activeCaptureSource = nil
        recognitionDescription = nil
        isStartingCapture = false
        livePartial = nil
    }

    func handle(_ update: TranscriptUpdate) {
        guard update.isFinal else {
            livePartial = update.text // partials are never used to trigger answers
            return
        }
        livePartial = nil
        let text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let isQuestion = settings.autoDetectQuestions && QuestionDetector.isQuestion(text)
        transcript.append(TranscriptSegment(text: text, source: update.source, isQuestion: isQuestion))
        if isQuestion { questionDetected(text, source: update.source, mode: settings.audioAnswerMode) }
    }

    // MARK: Helpers

    private func update(_ id: UUID, _ change: (inout Suggestion) -> Void) {
        guard let index = suggestions.firstIndex(where: { $0.id == id }) else { return }
        change(&suggestions[index])
    }

    private func beginContentIfNeeded() {
        if state == .stopped { clearContent(); state = .idle }
        if startedAt == nil { startedAt = Date() }
    }

    private func clearContent() {
        transcript.removeAll()
        suggestions.removeAll()
        pendingQuestions.removeAll()
        queuedImages.removeAll()
        deduplicator.reset()
        livePartial = nil
        errorMessage = nil
    }
}
