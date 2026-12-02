import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import InterviewCore

@Suite("Duplicate suppression")
struct DeduplicatorTests {
    @Test func blocksRepeatsAndPartials() {
        var d = QuestionDeduplicator()
        var r = false
        let t0 = Date()
        r = d.register("Tell me about a time you led a project?", now: t0); #expect(r)
        r = d.register("tell me about a time you led a project", now: t0.addingTimeInterval(5)); #expect(!r)     // same, different punctuation
        r = d.register("Tell me about a time you led a", now: t0.addingTimeInterval(6)); #expect(!r)              // partial transcript
        r = d.register("Can you tell me about a time you led a project?", now: t0.addingTimeInterval(7)); #expect(!r) // near-duplicate
        r = d.register("How would you design a cache?", now: t0.addingTimeInterval(8)); #expect(r)
        r = d.register("Tell me about a time you led a project?", now: t0.addingTimeInterval(500)); #expect(r)    // window expired
    }
}

@Suite("Screen question extraction")
struct ExtractorTests {
    func line(_ text: String, y: CGFloat, x: CGFloat = 0.1, h: CGFloat = 0.03) -> OCRLine {
        OCRLine(text: text, boundingBox: CGRect(x: x, y: y, width: 0.6, height: h))
    }

    @Test func joinsMultilineQuestions() {
        let result = ScreenQuestionExtractor.extract(from: [
            line("Problem 2", y: 0.10),
            line("Given an array of integers, how would you find the two num-", y: 0.20),
            line("bers that add up to a target value?", y: 0.235),
            line("Submit", y: 0.80),
        ])
        #expect(result.candidates == ["Given an array of integers, how would you find the two numbers that add up to a target value?"])
        #expect(result.fullText.contains("Submit"))
    }

    @Test func returnsSeveralCandidatesWhenAmbiguous() {
        let result = ScreenQuestionExtractor.extract(from: [
            line("What is a hash map?", y: 0.1),
            line("Why are you interested in this role?", y: 0.5),
        ])
        #expect(result.candidates.count == 2)
    }
}

// MARK: - Fakes

final class FakeScreenCapture: ScreenCaptureService, @unchecked Sendable {
    var error: Error?
    var delay: Duration = .zero
    private(set) var captureCount = 0
    let target = ScreenTarget(kind: .window(42), title: "Mock interview — Browser", size: CGSize(width: 800, height: 600))

    func availableTargets() async throws -> [ScreenTarget] {
        if let error { throw error }
        return [target]
    }

    func capture(_ target: ScreenTarget, region: CGRect?) async throws -> CGImage {
        captureCount += 1
        if delay > .zero { try? await Task.sleep(for: delay) }
        if let error { throw error }
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return context.makeImage()!
    }
}

final class FakeRecognizer: TextRecognizer, @unchecked Sendable {
    var text: String
    init(_ text: String) { self.text = text }
    func recognizeText(in image: CGImage) async throws -> [OCRLine] {
        text.split(separator: "\n").enumerated().map { i, line in
            OCRLine(text: String(line), boundingBox: CGRect(x: 0.1, y: 0.1 + Double(i) * 0.2, width: 0.6, height: 0.03))
        }
    }
}

@MainActor
@Suite("Question review, queueing and screen monitoring")
struct QuestionFlowTests {
    let settings: AppSettings
    let history: HistoryStore

    init() {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
        history = HistoryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"), defaults: defaults)
    }

    func makeSession(_ fake: FakeTranscriber? = nil, delay: Duration = .zero) -> SessionViewModel {
        SessionViewModel(settings: settings, history: history, transcriberFactory: { _, _ in fake },
                         aiServiceFactory: { MockAIService(tokenDelay: delay) })
    }

    @Test func reviewModeIsDefaultAndSupportsEditing() async {
        #expect(settings.audioAnswerMode == .review)
        let fake = FakeTranscriber()
        let session = makeSession(fake)
        session.audioSource = .microphone
        session.start()
        await waitUntil { session.isCapturing }
        fake.send("Tell me about a time you", final: false)   // partials never create questions
        fake.send("Tell me about a time you led a projet?")
        fake.send("Tell me about a time you led a projet?")   // repeated recognition result
        await waitUntil { session.transcript.count == 2 }
        #expect(session.pendingQuestions.count == 1)
        #expect(session.suggestions.isEmpty)

        let pending = session.pendingQuestions[0]
        session.updatePendingQuestion(pending.id, text: "Tell me about a time you led a project?")
        session.answerPendingQuestion(pending.id)
        #expect(session.pendingQuestions.isEmpty)
        #expect(session.suggestions.first?.question == "Tell me about a time you led a project?")
        #expect(session.suggestions.first?.source == .microphone)
    }

    @Test func transcriptCorrection() {
        let session = makeSession()
        session.typedQuestion = "Why us"
        session.submitTypedQuestion()
        let id = session.transcript[0].id
        session.updateSegment(id, text: "Why do you want to work with us?")
        #expect(session.transcript[0].text == "Why do you want to work with us?")
    }

    @Test func answersAreGeneratedOneAtATime() async {
        let session = makeSession(delay: .milliseconds(5))
        session.typedQuestion = "How would you design a cache?"
        session.submitTypedQuestion()
        session.typedQuestion = "Why this role?"
        session.submitTypedQuestion()
        #expect(session.streamingCount == 1)
        #expect(session.queuedCount == 1)
        await waitUntil(timeout: .seconds(10)) { session.suggestions.allSatisfy { $0.status == .complete } }
        #expect(session.suggestions.allSatisfy { $0.status == .complete })
    }

    @Test func audioAndScreenAtOnceProduceOneAnswer() {
        let session = makeSession()
        #expect(session.questionDetected("How would you design a rate limiter?", source: .systemAudio, mode: .auto) != .duplicate)
        #expect(session.questionDetected("How would you design a rate limiter", source: .screen, mode: .auto) == .duplicate)
        #expect(session.suggestions.count == 1)
    }

    @Test func screenPermissionDenialStopsMonitoring() async {
        let capture = FakeScreenCapture()
        let screen = ScreenMonitorViewModel(session: makeSession(), settings: settings, captureService: capture, recognizer: FakeRecognizer(""))
        await screen.refreshTargets()
        screen.selectedTargetID = capture.target.id
        capture.error = ScreenCaptureError.permissionDenied
        screen.startMonitoring()
        await waitUntil { !screen.isMonitoring }
        #expect(!screen.isMonitoring)
        #expect(screen.errorMessage?.contains("Screen Recording permission") == true)
    }

    @Test func stoppingMonitoringDiscardsInFlightCapture() async {
        let capture = FakeScreenCapture()
        capture.delay = .milliseconds(200)
        let session = makeSession()
        settings.screenAnswerMode = .auto
        let screen = ScreenMonitorViewModel(session: session, settings: settings, captureService: capture,
                                            recognizer: FakeRecognizer("How would you scale a database?"))
        await screen.refreshTargets()
        screen.selectedTargetID = capture.target.id
        screen.startMonitoring()
        await waitUntil { capture.captureCount == 1 }
        screen.stopMonitoring()
        #expect(!screen.isMonitoring && !screen.isCapturing)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(screen.lastRecognizedText.isEmpty)   // result of the in-flight capture was dropped
        #expect(session.suggestions.isEmpty && session.pendingQuestions.isEmpty)
        #expect(capture.captureCount == 1)
    }

    @Test func monitoringDebouncesUnchangedTextAndCooldown() async {
        var clock = Date()
        let capture = FakeScreenCapture()
        let recognizer = FakeRecognizer("How would you scale a database?")
        let session = makeSession()
        settings.screenAnswerMode = .auto
        settings.screenCooldown = 30
        let screen = ScreenMonitorViewModel(session: session, settings: settings, captureService: capture, recognizer: recognizer, now: { clock })
        await screen.refreshTargets()
        screen.selectedTargetID = capture.target.id

        await screen.performCapture(forced: false, generation: 0)  // first sighting: wait to settle
        #expect(session.suggestions.isEmpty)
        await screen.performCapture(forced: false, generation: 0)  // stable: answer
        #expect(session.suggestions.count == 1)
        await screen.performCapture(forced: false, generation: 0)  // unchanged: skipped
        #expect(session.suggestions.count == 1)

        recognizer.text = "What is eventual consistency?"
        clock = clock.addingTimeInterval(5)
        await screen.performCapture(forced: false, generation: 0)
        await screen.performCapture(forced: false, generation: 0)
        #expect(session.suggestions.count == 1)                       // cooldown: sent to review instead
        #expect(session.pendingQuestions.map(\.text) == ["What is eventual consistency?"])
    }

    @Test func screenshotsOnlyWithConsentAndCapableModel() async {
        let capture = FakeScreenCapture()
        let session = makeSession()
        let screen = ScreenMonitorViewModel(session: session, settings: settings, captureService: capture, recognizer: FakeRecognizer("Why this role?"))
        await screen.refreshTargets()
        screen.selectedTargetID = capture.target.id
        await screen.captureOnce()
        #expect(session.pendingQuestions.first?.image == nil)          // consent off by default

        settings.allowScreenshotUpload = true
        session.discardSession()
        await screen.captureOnce()
        #expect(session.pendingQuestions.first?.image != nil)          // mock provider accepts images
    }
}

@Suite("Voice pipeline safeguards")
struct VoicePipelineTests {
    final class NoopCapture: AudioCaptureService {
        var isCapturing = false
        private(set) var started = false
        func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) async throws { started = true }
        func stop() {}
    }

    final class NoopTranscriber: TranscriptionService {
        private(set) var started = false
        func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> { started = true; return AsyncThrowingStream { $0.finish() } }
        func append(_ buffer: AVAudioPCMBuffer) {}
        func stop() {}
    }

    /// Outside an .app (swift run / VS Code / test runner) the pipeline must refuse before any permission
    /// request, instead of being killed by macOS privacy protection.
    @Test func refusesOutsideAppBundleBeforeRequestingPermissions() async {
        #expect(!AudioTranscriptionPipeline.isRunningAsAppBundle)
        let capture = NoopCapture(), transcriber = NoopTranscriber()
        let pipeline = AudioTranscriptionPipeline(source: .microphone, capture: capture, transcriber: transcriber)
        await #expect(throws: TranscriptionError.notRunningAsApp) { _ = try await pipeline.start() }
        #expect(!capture.started && !transcriber.started)
    }

    @Test func silenceErrorsDoNotStopTranscription() {
        #expect(SpeechTranscriptionService.isBenign(NSError(domain: "kAFAssistantErrorDomain", code: 1110)))  // no speech detected
        #expect(SpeechTranscriptionService.isBenign(NSError(domain: "kLSRErrorDomain", code: 301)))           // task cancelled
        #expect(!SpeechTranscriptionService.isBenign(NSError(domain: "kAFAssistantErrorDomain", code: 1101)))
    }
}
