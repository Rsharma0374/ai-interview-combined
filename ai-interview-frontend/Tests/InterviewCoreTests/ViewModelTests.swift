import Foundation
import Testing
@testable import InterviewCore

/// Fake transcriber that records start/stop and lets tests push updates.
final class FakeTranscriber: LiveTranscriber {
    let source: TranscriptSource
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRunning = false
    private var continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation?
    var failure: Error?

    init(source: TranscriptSource = .microphone) { self.source = source }

    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        startCount += 1
        if let failure { throw failure }
        isRunning = true
        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func send(_ text: String, final: Bool = true) { continuation?.yield(TranscriptUpdate(text: text, isFinal: final, source: source)) }

    func stop() {
        stopCount += 1
        isRunning = false
        continuation?.finish()
        continuation = nil
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Suite("Session view model")
struct SessionViewModelTests {
    let defaults: UserDefaults
    let settings: AppSettings
    let history: HistoryStore

    init() {
        defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        history = HistoryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), defaults: defaults)
    }

    func makeVM(_ fake: FakeTranscriber? = nil) -> SessionViewModel {
        SessionViewModel(settings: settings, history: history,
                         transcriberFactory: { _, _ in fake },
                         aiServiceFactory: { MockAIService(tokenDelay: .zero) })
    }

    @Test func typedQuestionStreamsSuggestion() async {
        let vm = makeVM()
        vm.typedQuestion = "How would you design a cache?"
        vm.submitTypedQuestion()
        #expect(vm.transcript.count == 1)
        #expect(vm.suggestions.count == 1)
        await waitUntil { vm.suggestions.first?.status == .complete }
        #expect(vm.suggestions.first?.status == .complete)
        #expect(vm.suggestions.first?.category == .technical)
        #expect(vm.suggestions.first?.text.contains("I'd start by clarifying") == true) // candidate's first-person answer
    }

    @Test func detectedQuestionTriggersSuggestionInAutoMode() async {
        settings.audioAnswerMode = .auto
        let fake = FakeTranscriber()
        let vm = makeVM(fake)
        vm.audioSource = .microphone
        vm.start()
        await waitUntil { vm.isMicrophoneActive }
        #expect(vm.isMicrophoneActive)
        fake.send("Tell me about", final: false)
        await waitUntil { vm.livePartial != nil }
        #expect(vm.livePartial == "Tell me about")
        fake.send("Tell me about a time you led a project.")
        fake.send("Great, thanks.")
        await waitUntil { vm.transcript.count == 2 }
        #expect(vm.transcript.filter(\.isQuestion).count == 1)
        #expect(vm.suggestions.count == 1)
    }

    @Test func pauseAndStopEndCaptureImmediately() async {
        let fake = FakeTranscriber()
        let vm = makeVM(fake)
        vm.audioSource = .microphone
        vm.start()
        await waitUntil { vm.isCapturing }
        vm.pause()
        #expect(!fake.isRunning)
        #expect(!vm.isCapturing)
        #expect(vm.state == .paused)

        vm.start()
        await waitUntil { vm.isCapturing }
        #expect(fake.startCount == 2)
        vm.typedQuestion = "Why this role?"
        vm.submitTypedQuestion()
        vm.stop()
        #expect(!fake.isRunning)
        #expect(vm.state == .stopped)
        #expect(history.records.count == 1)
    }

    @Test func captureFailureFallsBackToTyped() async {
        let fake = FakeTranscriber()
        fake.failure = CaptureError.microphonePermissionDenied
        let vm = makeVM(fake)
        vm.audioSource = .microphone
        vm.start()
        await waitUntil { vm.errorMessage != nil }
        #expect(vm.errorMessage?.contains("Typed questions still work") == true)
        #expect(!vm.isCapturing)
        #expect(vm.state == .running)
    }

    @Test func providerErrorsAreShownOnTheSuggestion() async {
        let vm = SessionViewModel(settings: settings, history: history, transcriberFactory: { _, _ in nil },
                                  aiServiceFactory: { throw AIServiceError.missingAPIKey })
        vm.typedQuestion = "Why us?"
        vm.submitTypedQuestion()
        guard case .failed(let message) = vm.suggestions.first?.status else { Issue.record("expected failure"); return }
        #expect(message.contains("API key"))
    }

    @Test func stopCancelsStreams() async {
        let vm = SessionViewModel(settings: settings, history: history, transcriberFactory: { _, _ in nil },
                                  aiServiceFactory: { MockAIService(tokenDelay: .milliseconds(100)) })
        vm.start()
        vm.typedQuestion = "Describe your strengths"
        vm.submitTypedQuestion()
        vm.stop()
        #expect(vm.suggestions.first?.status == .cancelled)
    }

    @Test func externalProviderRequiresConsentAndKey() throws {
        settings.provider = .anthropic
        #expect(throws: AIServiceError.consentRequired(provider: AIProviderKind.anthropic.displayName)) { try settings.makeAIService() }
        settings.grantConsent(for: .anthropic)
        #expect(throws: AIServiceError.missingAPIKey) { try settings.makeAIService() }
        try settings.credentials.save("sk-test", account: AIProviderKind.anthropic.keychainAccount)
        #expect(try settings.makeAIService().sendsDataExternally)
        settings.revokeConsent(for: .anthropic)
        #expect(settings.provider == .mock) // never switched to another external provider
    }
}

@MainActor
@Suite("Practice and history")
struct PracticeHistoryTests {
    @Test func practiceLoopProducesFeedbackAndHistory() async {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        let history = HistoryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), defaults: defaults)
        let vm = PracticeViewModel(settings: settings, history: history, contextProvider: { InterviewContext(type: .behavioral) },
                                   transcriberFactory: { _, _ in nil }, aiServiceFactory: { MockAIService(tokenDelay: .zero) })
        vm.askNextQuestion()
        await waitUntil { vm.phase == .awaitingAnswer }
        #expect(!vm.currentQuestion.isEmpty)
        vm.answerDraft = "The situation was a launch. My task was testing. I led the plan. The result was an on-time release."
        vm.submitAnswer()
        await waitUntil { vm.phase == .reviewed }
        #expect(vm.feedback.contains("**Clarity:**"))
        #expect(vm.turns.count == 1)
        vm.endPractice()
        #expect(history.records.first?.practiceTurns.count == 1)
    }

    @Test func persistenceIsOptInAndDeletable() throws {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        let store = HistoryStore(fileURL: url, defaults: defaults)
        let record = SessionRecord(kind: .live, startedAt: Date(), endedAt: Date(), interviewType: .general,
                                   transcript: [TranscriptSegment(text: "Why us?", source: .typed, isQuestion: true)])
        store.add(record)
        #expect(!FileManager.default.fileExists(atPath: url.path))   // memory only by default
        store.setPersistence(true)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let reloaded = HistoryStore(fileURL: url, defaults: defaults)
        #expect(reloaded.records.count == 1)
        store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(HistoryStore.markdown(for: record).contains("Why us?"))
    }
}
