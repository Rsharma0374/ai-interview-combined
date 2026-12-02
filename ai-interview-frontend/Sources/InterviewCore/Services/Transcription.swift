import AVFoundation
import Foundation
import Speech

public enum TranscriptionError: LocalizedError, Equatable {
    case permissionDenied
    case recognizerUnavailable
    case onDeviceUnavailable
    case notRunningAsApp
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Speech recognition is off. Enable it in System Settings › Privacy & Security › Speech Recognition, or use typed questions."
        case .recognizerUnavailable:
            return "Speech recognition is not available right now for this language."
        case .onDeviceUnavailable:
            return "On-device speech recognition is not available for this language on this Mac. To use Apple's server-based recognition (audio is sent to Apple), allow cloud transcription in Settings › Audio & Privacy, or type questions."
        case .notRunningAsApp:
            return "Voice input needs the app to run as an .app bundle. When started with `swift run` or from VS Code, macOS applies Terminal's or VS Code's privacy permissions and stops the app. Run ./scripts/build-app.sh and open “build/AI Interview Assistant.app”."
        case .failed(let message):
            return "Transcription stopped: \(message)"
        }
    }
}

/// Converts audio buffers into transcript updates.
public protocol TranscriptionService: AnyObject {
    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error>
    /// Called from the audio thread.
    func append(_ buffer: AVAudioPCMBuffer)
    func stop()
    /// Where recognition runs, once started (e.g. "On-device"), for display.
    var recognitionDescription: String? { get }
}

public extension TranscriptionService {
    var recognitionDescription: String? { nil }
}

/// A running capture → transcription pipeline as seen by view models.
public protocol LiveTranscriber: AnyObject {
    var source: TranscriptSource { get }
    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error>
    func stop()
    var recognitionDescription: String? { get }
}

public extension LiveTranscriber {
    var recognitionDescription: String? { nil }
}

/// Connects an `AudioCaptureService` to a `TranscriptionService`.
public final class AudioTranscriptionPipeline: LiveTranscriber {
    public let source: TranscriptSource
    private let capture: AudioCaptureService
    private let transcriber: TranscriptionService

    public init(source: TranscriptSource, capture: AudioCaptureService, transcriber: TranscriptionService) {
        self.source = source
        self.capture = capture
        self.transcriber = transcriber
    }

    public var recognitionDescription: String? { transcriber.recognitionDescription }

    /// macOS attributes microphone and speech permissions to the *responsible* app. A bare executable
    /// launched by Terminal or VS Code is killed by TCC when it asks for speech recognition, so voice
    /// input is only attempted from an .app bundle.
    nonisolated(unsafe) public static var requiresAppBundle = true

    public static var isRunningAsAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    public func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        if Self.requiresAppBundle && !Self.isRunningAsAppBundle { throw TranscriptionError.notRunningAsApp }
        let updates = try await transcriber.start()
        do {
            let transcriber = self.transcriber
            try await capture.start { buffer in transcriber.append(buffer) }
        } catch {
            transcriber.stop()
            throw error
        }
        return updates
    }

    public func stop() {
        capture.stop()       // stop audio first so nothing more is captured
        transcriber.stop()
    }
}

// MARK: - Apple Speech framework

/// Live transcription with `SFSpeechRecognizer`. On-device recognition is always preferred;
/// Apple's server recognition is used only when on-device is unsupported and the user consented.
/// This is independent of the AI provider: no chat-model key is used for speech.
/// Utterances are segmented on silence:
/// when the partial text stops changing for `silenceInterval`, it is emitted as final and a
/// fresh recognition task starts (this also avoids per-task duration limits).
public final class SpeechTranscriptionService: TranscriptionService, @unchecked Sendable {
    private let locale: Locale
    private let allowServerRecognition: Bool
    private var requiresOnDevice = true
    private let silenceInterval: TimeInterval
    private let source: TranscriptSource

    // Recursive: the recognizer may invoke its handler synchronously while we hold the lock.
    private let lock = NSRecursiveLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation?
    private var generation = 0
    private var pendingText = ""
    private var lastChange = Date()
    private var consecutiveErrors = 0
    private var silenceTask: Task<Void, Never>?
    private var running = false

    public init(source: TranscriptSource, locale: Locale = .current, allowServerRecognition: Bool = false, silenceInterval: TimeInterval = 1.4) {
        self.source = source
        self.locale = locale
        self.allowServerRecognition = allowServerRecognition
        self.silenceInterval = silenceInterval
    }

    public var recognitionDescription: String? {
        lock.lock(); defer { lock.unlock() }
        guard running else { return nil }
        return requiresOnDevice ? "On-device" : "Apple server"
    }

    public static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    public func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        guard await Self.requestAuthorization() == .authorized else { throw TranscriptionError.permissionDenied }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw TranscriptionError.recognizerUnavailable
        }
        let onDevice = recognizer.supportsOnDeviceRecognition
        if !onDevice && !allowServerRecognition { throw TranscriptionError.onDeviceUnavailable }

        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream()
        begin(recognizer: recognizer, continuation: continuation, onDevice: onDevice)

        silenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                self?.checkSilence()
            }
        }
        return stream
    }

    private func begin(recognizer: SFSpeechRecognizer, continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation, onDevice: Bool) {
        lock.lock()
        defer { lock.unlock() }
        requiresOnDevice = onDevice
        self.recognizer = recognizer
        self.continuation = continuation
        running = true
        consecutiveErrors = 0
        pendingText = ""
        beginTaskLocked()
    }

    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = running ? self.request : nil
        lock.unlock()
        request?.append(buffer)
    }

    public func stop() {
        silenceTask?.cancel()
        silenceTask = nil
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        flushPendingLocked()
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.finish()
    }

    // MARK: Internals (call with lock held)

    private func beginTaskLocked() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = requiresOnDevice
        request.taskHint = .dictation
        generation += 1
        let myGeneration = generation
        self.request = request
        self.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handle(result: result, error: error, generation: myGeneration)
        }
    }

    private func flushPendingLocked() {
        let text = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingText = ""
        if !text.isEmpty { continuation?.yield(TranscriptUpdate(text: text, isFinal: true, source: source)) }
    }

    private func rotateLocked() {
        flushPendingLocked()
        request?.endAudio()
        task?.cancel()
        beginTaskLocked()
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, generation callbackGeneration: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard running, callbackGeneration == generation else { return }

        if let result {
            consecutiveErrors = 0
            let text = result.bestTranscription.formattedString
            if text != pendingText {
                pendingText = text
                lastChange = Date()
                continuation?.yield(TranscriptUpdate(text: text, isFinal: false, source: source))
            }
            if result.isFinal { rotateLocked() }
            return
        }

        if let error {
            // "No speech detected", retry and cancellation errors are normal during pauses and must not
            // count towards giving up — otherwise transcription silently died after a few quiet moments.
            if pendingText.isEmpty && !Self.isBenign(error) { consecutiveErrors += 1 }
            if consecutiveErrors > 5 {
                running = false
                continuation?.finish(throwing: TranscriptionError.failed(error.localizedDescription))
                continuation = nil
                return
            }
            rotateLocked()
        }
    }

    /// Speech framework errors that just mean "nothing was said" or "task ended".
    static func isBenign(_ error: Error) -> Bool {
        let e = error as NSError
        switch (e.domain, e.code) {
        case ("kAFAssistantErrorDomain", 203), ("kAFAssistantErrorDomain", 216),
             ("kAFAssistantErrorDomain", 1110), ("kLSRErrorDomain", 301):
            return true
        default:
            return false
        }
    }

    private func checkSilence() {
        lock.lock()
        defer { lock.unlock() }
        guard running, !pendingText.isEmpty, Date().timeIntervalSince(lastChange) >= silenceInterval else { return }
        rotateLocked()
    }
}

// MARK: - Simulated transcriber (demo / tests)

/// Plays a scripted interviewer so question detection and suggestions can be tried
/// without microphone, speech or screen-recording permissions.
public final class SimulatedTranscriber: LiveTranscriber {
    public let source: TranscriptSource = .simulated
    private let lines: [String]
    private let wordDelay: Duration
    private let pauseBetweenLines: Duration
    private var task: Task<Void, Never>?
    private var continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation?

    public static let defaultScript = [
        "Thanks for joining today. Let's get started.",
        "Can you walk me through your background?",
        "Tell me about a time you disagreed with a teammate.",
        "How would you design a rate limiter for a public API?",
        "Why are you interested in this role?",
    ]

    public init(lines: [String] = SimulatedTranscriber.defaultScript, wordDelay: Duration = .milliseconds(180), pauseBetweenLines: Duration = .seconds(6)) {
        self.lines = lines
        self.wordDelay = wordDelay
        self.pauseBetweenLines = pauseBetweenLines
    }

    public func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error> {
        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, Error>.makeStream()
        self.continuation = continuation
        let lines = self.lines, wordDelay = self.wordDelay, pause = self.pauseBetweenLines
        task = Task {
            for line in lines {
                var partial: [Substring] = []
                for word in line.split(separator: " ") {
                    if Task.isCancelled { return }
                    partial.append(word)
                    continuation.yield(TranscriptUpdate(text: partial.joined(separator: " "), isFinal: false, source: .simulated))
                    try? await Task.sleep(for: wordDelay)
                }
                if Task.isCancelled { return }
                continuation.yield(TranscriptUpdate(text: line, isFinal: true, source: .simulated))
                try? await Task.sleep(for: pause)
            }
            continuation.finish()
        }
        return stream
    }

    public func stop() {
        task?.cancel()
        task = nil
        continuation?.finish()
        continuation = nil
    }
}
