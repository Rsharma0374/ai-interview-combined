import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

public enum CaptureError: LocalizedError, Equatable {
    case microphonePermissionDenied
    case screenRecordingPermissionDenied
    case noInputDevice
    case noDisplay
    case engineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone access is off. Enable it in System Settings › Privacy & Security › Microphone, or use typed questions."
        case .screenRecordingPermissionDenied:
            return "System audio needs Screen & System Audio Recording permission (System Settings › Privacy & Security). Relaunch the app after granting it, or use the microphone instead."
        case .noInputDevice:
            return "No microphone input device is available."
        case .noDisplay:
            return "No display was found to attach system-audio capture to."
        case .engineFailed(let message):
            return "Audio capture failed: \(message)"
        }
    }
}

/// Delivers raw audio buffers. Implementations must stop delivering immediately on `stop()`.
public protocol AudioCaptureService: AnyObject {
    var isCapturing: Bool { get }
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) async throws
    func stop()
}

// MARK: - Microphone

public final class MicrophoneCaptureService: AudioCaptureService {
    private let engine = AVAudioEngine()
    public private(set) var isCapturing = false

    public init() {}

    public static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) async throws {
        guard await Self.requestPermission() else { throw CaptureError.microphonePermissionDenied }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInputDevice }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            onBuffer(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureError.engineFailed(error.localizedDescription)
        }
        isCapturing = true
    }

    public func stop() {
        guard isCapturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isCapturing = false
    }
}

// MARK: - System audio (ScreenCaptureKit)

/// Captures audio that other apps play (e.g. the interviewer's voice in a mock-interview call)
/// using ScreenCaptureKit's documented audio capture (macOS 13+). Requires the
/// "Screen & System Audio Recording" permission. This app's own audio is excluded.
public final class SystemAudioCaptureService: NSObject, AudioCaptureService, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private let queue = DispatchQueue(label: "AIInterviewAssistant.systemAudio")
    public private(set) var isCapturing = false

    public override init() { super.init() }

    public static var hasScreenRecordingPermission: Bool { CGPreflightScreenCaptureAccess() }

    public func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            // Triggers the system prompt the first time; afterwards the user must enable it in Settings.
            // AppKit/TCC UI must be driven from the main thread.
            _ = await MainActor.run { CGRequestScreenCaptureAccess() }
            throw CaptureError.screenRecordingPermissionDenied
        }
        guard let display = content.displays.first else { throw CaptureError.noDisplay }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1
        // Video cannot be disabled entirely; keep it tiny and infrequent. Frames are discarded.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.onBuffer = onBuffer
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch {
            self.onBuffer = nil
            throw CaptureError.engineFailed(error.localizedDescription)
        }
        self.stream = stream
        isCapturing = true
    }

    public func stop() {
        guard isCapturing else { return }
        isCapturing = false
        queue.sync { onBuffer = nil }
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let onBuffer, let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        onBuffer(buffer)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        isCapturing = false
        queue.async { [weak self] in self?.onBuffer = nil }
    }

    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription,
              var asbd = description.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
