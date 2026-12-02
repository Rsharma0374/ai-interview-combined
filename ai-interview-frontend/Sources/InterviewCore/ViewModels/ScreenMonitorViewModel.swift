import CoreGraphics
import Foundation
import Observation

/// Captures a user-selected window, display or region, runs on-device OCR, and hands likely
/// questions to the session (review list by default, or auto-answer).
///
/// Duplicate protection, in order: unchanged OCR text is skipped (change detection); changed
/// text must be identical on two consecutive captures before it is used (debounce); automatic
/// answers respect a cooldown; and the session's `QuestionDeduplicator` drops repeats from any source.
@MainActor
@Observable
public final class ScreenMonitorViewModel {
    public private(set) var targets: [ScreenTarget] = []
    public var selectedTargetID: String? { didSet { if oldValue != selectedTargetID { region = nil; resetDetectionState() } } }
    /// Optional crop of the selected target, normalised 0–1 with a top-left origin.
    public var region: CGRect? { didSet { if oldValue != region { resetDetectionState() } } }

    public private(set) var isMonitoring = false
    public private(set) var isCapturing = false
    public private(set) var isLoadingTargets = false
    /// OCR text from the most recent capture, shown for review.
    public private(set) var lastRecognizedText = ""
    public private(set) var lastCandidates: [String] = []
    public private(set) var lastCaptureAt: Date?
    public private(set) var statusMessage: String?
    public var errorMessage: String?
    /// Transient preview for drawing a region. Held in memory only while the region picker is open.
    public private(set) var previewImage: CGImage?

    @ObservationIgnored private let session: SessionViewModel
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let captureService: ScreenCaptureService
    @ObservationIgnored private let recognizer: TextRecognizer
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastProcessedKey: String?
    @ObservationIgnored private var pendingKey: String?
    @ObservationIgnored private var lastAutoAnswerAt: Date?

    public init(session: SessionViewModel, settings: AppSettings,
                captureService: ScreenCaptureService = SCScreenCaptureService(),
                recognizer: TextRecognizer = VisionTextRecognizer(),
                now: @escaping () -> Date = Date.init) {
        self.session = session
        self.settings = settings
        self.captureService = captureService
        self.recognizer = recognizer
        self.now = now
    }

    public var selectedTarget: ScreenTarget? { targets.first { $0.id == selectedTargetID } }
    public var isActive: Bool { isMonitoring || isCapturing }

    // MARK: Targets

    public func refreshTargets() async {
        isLoadingTargets = true
        defer { isLoadingTargets = false }
        do {
            targets = try await captureService.availableTargets()
            errorMessage = nil
            if let id = selectedTargetID, !targets.contains(where: { $0.id == id }) { selectedTargetID = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loadPreview() async {
        guard let target = selectedTarget else { return }
        do {
            previewImage = try await captureService.capture(target, region: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearPreview() { previewImage = nil }

    // MARK: Capture

    /// One capture → OCR → question detection, ignoring change detection and debounce.
    public func captureOnce() async {
        guard !isCapturing else { return }
        guard selectedTarget != nil else { errorMessage = "Choose a window or display first."; return }
        await performCapture(forced: true, generation: generation)
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        guard selectedTarget != nil else { errorMessage = "Choose a window or display first."; return }
        errorMessage = nil
        generation += 1
        let myGeneration = generation
        isMonitoring = true
        statusMessage = "Monitoring every \(Int(settings.screenCaptureInterval)) s"
        monitorTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.generation == myGeneration {
                await self.performCapture(forced: false, generation: myGeneration)
                let interval = max(1, self.settings.screenCaptureInterval)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Stops immediately. A capture or OCR already in flight is discarded when it returns.
    public func stopMonitoring() {
        generation += 1
        monitorTask?.cancel()
        monitorTask = nil
        isMonitoring = false
        isCapturing = false
        pendingKey = nil
        if statusMessage != nil { statusMessage = "Monitoring stopped" }
    }

    func performCapture(forced: Bool, generation myGeneration: Int) async {
        guard let target = selectedTarget else { return }
        isCapturing = true
        defer { if generation == myGeneration { isCapturing = false } }

        let image: CGImage
        let lines: [OCRLine]
        do {
            image = try await captureService.capture(target, region: region)
            guard generation == myGeneration, !Task.isCancelled else { return }
            lines = try await recognizer.recognizeText(in: image)
            guard generation == myGeneration, !Task.isCancelled else { return }
        } catch {
            guard generation == myGeneration else { return }
            errorMessage = error.localizedDescription
            if isMonitoring { stopMonitoring() } // e.g. permission revoked or window closed
            return
        }

        let result = ScreenQuestionExtractor.extract(from: lines)
        lastRecognizedText = result.fullText
        lastCandidates = result.candidates
        lastCaptureAt = now()
        errorMessage = nil

        let key = QuestionDeduplicator.normalize(result.fullText)
        if !forced {
            if key == lastProcessedKey { statusMessage = "No change on screen"; return }
            if key != pendingKey {
                pendingKey = key
                statusMessage = "Screen changed; waiting for it to settle"
                return
            }
        }
        lastProcessedKey = key
        pendingKey = nil
        handle(result.candidates, image: image, forced: forced)
    }

    private func handle(_ candidates: [String], image: CGImage, forced: Bool) {
        guard !candidates.isEmpty else {
            statusMessage = "No question detected. Captured text is shown below; you can type the question instead."
            return
        }
        // Screenshots are attached only with consent and only for image-capable models; never saved.
        let attachment: AIImage? = (settings.allowScreenshotUpload && settings.currentModelSupportsImages)
            ? image.jpegData().map { AIImage(data: $0) } : nil

        let cooldownActive = lastAutoAnswerAt.map { now().timeIntervalSince($0) < settings.screenCooldown } ?? false
        let canAutoAnswer = settings.screenAnswerMode == .auto && candidates.count == 1 && (forced || !cooldownActive)

        if canAutoAnswer {
            switch session.questionDetected(candidates[0], source: .screen, image: attachment, mode: .auto) {
            case .answering:
                lastAutoAnswerAt = now()
                statusMessage = "Answering the detected question"
            case .duplicate:
                statusMessage = "Question already answered or queued"
            case .pendingReview:
                break
            }
            return
        }

        // Review mode, multiple candidates (ambiguous), or cooldown: hand them to the review list.
        var added = 0
        for candidate in candidates {
            if case .pendingReview = session.questionDetected(candidate, source: .screen, image: attachment, mode: .review) { added += 1 }
        }
        if added == 0 {
            statusMessage = "Detected question(s) were already handled"
        } else if settings.screenAnswerMode == .auto && candidates.count > 1 {
            statusMessage = "\(added) possible questions found. Pick one to answer in the review list."
        } else if settings.screenAnswerMode == .auto && cooldownActive {
            statusMessage = "Cooldown active; question added to the review list"
        } else {
            statusMessage = "\(added) question\(added == 1 ? "" : "s") added for review"
        }
    }

    private func resetDetectionState() {
        lastProcessedKey = nil
        pendingKey = nil
    }
}
