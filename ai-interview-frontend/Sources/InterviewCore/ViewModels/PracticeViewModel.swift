import Foundation
import Observation

/// Practice mode: the AI asks a question, waits for the user's typed or dictated answer,
/// then streams feedback on clarity, relevance and completeness.
@MainActor
@Observable
public final class PracticeViewModel {
    public enum Phase: Equatable {
        case idle, asking, awaitingAnswer, evaluating, reviewed
    }

    public private(set) var phase: Phase = .idle
    public private(set) var currentQuestion = ""
    public var answerDraft = ""
    public private(set) var dictationPartial: String?
    public private(set) var feedback = ""
    public private(set) var turns: [PracticeTurn] = []
    public private(set) var isDictating = false
    public var errorMessage: String?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let contextProvider: @MainActor () -> InterviewContext
    @ObservationIgnored private let transcriberFactory: LiveTranscriberFactory
    @ObservationIgnored private let aiServiceFactory: @MainActor () throws -> AIResponseService
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamID = UUID()
    @ObservationIgnored private var dictation: LiveTranscriber?
    @ObservationIgnored private var dictationGeneration = 0
    @ObservationIgnored private var startedAt: Date?

    public init(settings: AppSettings,
                history: HistoryStore,
                contextProvider: @escaping @MainActor () -> InterviewContext,
                transcriberFactory: LiveTranscriberFactory? = nil,
                aiServiceFactory: (@MainActor () throws -> AIResponseService)? = nil) {
        self.settings = settings
        self.history = history
        self.contextProvider = contextProvider
        self.transcriberFactory = transcriberFactory ?? { DefaultTranscribers.make($0, settings: $1) }
        self.aiServiceFactory = aiServiceFactory ?? { [settings] in try settings.makeAIService() }
    }

    public var isBusy: Bool { phase == .asking || phase == .evaluating }

    public func askNextQuestion() {
        stopDictation()
        streamTask?.cancel()
        errorMessage = nil
        if startedAt == nil { startedAt = Date() }
        currentQuestion = ""
        answerDraft = ""
        feedback = ""
        phase = .asking

        let request = PromptBuilder.practiceQuestion(context: contextProvider(), previousQuestions: turns.map(\.question), style: settings.answerStyle)
        run(request, append: { [weak self] in self?.currentQuestion += $0 }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.currentQuestion = self.currentQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                self.phase = self.currentQuestion.isEmpty ? .idle : .awaitingAnswer
            case .failure(let message):
                self.errorMessage = message
                self.phase = .idle
            }
        }
    }

    public func submitAnswer() {
        stopDictation()
        let answer = answerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .awaitingAnswer, !answer.isEmpty else { return }
        errorMessage = nil
        feedback = ""
        phase = .evaluating
        let question = currentQuestion

        let request = PromptBuilder.practiceFeedback(question: question, answer: answer, context: contextProvider(), style: settings.answerStyle)
        run(request, append: { [weak self] in self?.feedback += $0 }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.turns.append(PracticeTurn(question: question, answer: answer, feedback: self.feedback))
                self.phase = .reviewed
            case .failure(let message):
                self.errorMessage = message
                self.phase = .awaitingAnswer // keep the answer so the user can retry
            }
        }
    }

    public func cancelStreaming() {
        streamTask?.cancel()
    }

    /// Ends practice, saving completed turns to (in-memory) history.
    public func endPractice() {
        stopDictation()
        streamID = UUID()
        streamTask?.cancel()
        if let startedAt, !turns.isEmpty {
            history.add(SessionRecord(kind: .practice, startedAt: startedAt, endedAt: Date(), interviewType: contextProvider().type, practiceTurns: turns))
        }
        startedAt = nil
        turns = []
        currentQuestion = ""
        answerDraft = ""
        feedback = ""
        phase = .idle
    }

    // MARK: Dictation

    public func toggleDictation() {
        isDictating ? stopDictation() : startDictation()
    }

    public func startDictation() {
        guard !isDictating, phase == .awaitingAnswer, let transcriber = transcriberFactory(.microphone, settings) else { return }
        dictationGeneration += 1
        let generation = dictationGeneration
        dictation = transcriber
        isDictating = true
        errorMessage = nil

        Task { [weak self] in
            do {
                let updates = try await transcriber.start()
                guard let self, generation == self.dictationGeneration else { transcriber.stop(); return }
                for try await update in updates {
                    if update.isFinal {
                        self.dictationPartial = nil
                        let separator = self.answerDraft.isEmpty || self.answerDraft.hasSuffix(" ") ? "" : " "
                        self.answerDraft += separator + update.text
                    } else {
                        self.dictationPartial = update.text
                    }
                }
                if generation == self.dictationGeneration { self.isDictating = false; self.dictation = nil }
            } catch {
                transcriber.stop()
                guard let self, generation == self.dictationGeneration else { return }
                self.isDictating = false
                self.dictation = nil
                self.dictationPartial = nil
                self.errorMessage = error.localizedDescription + " You can type your answer instead."
            }
        }
    }

    public func stopDictation() {
        guard isDictating else { return }
        // Keep the generation so the final flushed segment is still appended, then the loop ends.
        dictation?.stop()
        dictation = nil
        isDictating = false
        dictationPartial = nil
    }

    // MARK: Streaming helper

    private enum StreamResult { case success, failure(String) }

    private func run(_ request: AIRequest, append: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (StreamResult) -> Void) {
        let service: AIResponseService
        do {
            service = try aiServiceFactory()
        } catch {
            completion(.failure(error.localizedDescription))
            return
        }
        let id = UUID()
        streamID = id
        streamTask = Task { [weak self] in
            // Ignore output from a stream that has been superseded by a newer request.
            let isCurrent: @MainActor () -> Bool = { self?.streamID == id }
            do {
                for try await chunk in service.stream(request) where isCurrent() { append(chunk) }
                guard isCurrent() else { return }
                completion(Task.isCancelled ? .failure("Cancelled.") : .success)
            } catch {
                guard isCurrent() else { return }
                completion(.failure(error.localizedDescription))
            }
        }
    }
}
