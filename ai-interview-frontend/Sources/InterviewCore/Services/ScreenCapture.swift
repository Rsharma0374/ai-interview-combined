import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// A user-selected window or display. `region` (normalised 0–1, top-left origin) optionally crops it.
public struct ScreenTarget: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case display(CGDirectDisplayID)
        case window(CGWindowID)
    }

    public var kind: Kind
    public var title: String
    public var size: CGSize

    public init(kind: Kind, title: String, size: CGSize) {
        self.kind = kind
        self.title = title
        self.size = size
    }

    public var id: String {
        switch kind {
        case .display(let id): return "display-\(id)"
        case .window(let id): return "window-\(id)"
        }
    }

    public var isDisplay: Bool { if case .display = kind { return true } else { return false } }
}

public enum ScreenCaptureError: LocalizedError, Equatable {
    case permissionDenied
    case targetUnavailable
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is off. Enable it for this app in System Settings › Privacy & Security › Screen & System Audio Recording, then relaunch the app."
        case .targetUnavailable:
            return "The selected window or display is no longer available. Refresh the list and choose again."
        case .captureFailed(let message):
            return "Screen capture failed: \(message)"
        }
    }
}

/// Lists capture targets and grabs single frames. Implementations must exclude this app's own windows.
public protocol ScreenCaptureService: AnyObject {
    func availableTargets() async throws -> [ScreenTarget]
    func capture(_ target: ScreenTarget, region: CGRect?) async throws -> CGImage
}

/// Single-frame capture with ScreenCaptureKit's `SCScreenshotManager` (macOS 14+).
/// - Window targets never include this app's windows (they are filtered out of the list).
/// - Display targets use a filter that excludes this app, so the assistant cannot read its own output.
public final class SCScreenCaptureService: ScreenCaptureService {
    public init() {}

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt (first time only). Must run on the main thread.
    @MainActor
    public static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    private func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            if !Self.hasPermission {
                _ = await MainActor.run { Self.requestPermission() }
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }
    }

    private static func isOwn(_ app: SCRunningApplication?) -> Bool {
        guard let app else { return false }
        return app.processID == ProcessInfo.processInfo.processIdentifier
            || (Bundle.main.bundleIdentifier != nil && app.bundleIdentifier == Bundle.main.bundleIdentifier)
    }

    public func availableTargets() async throws -> [ScreenTarget] {
        let content = try await shareableContent()
        let displays = content.displays.enumerated().map { index, display in
            ScreenTarget(kind: .display(display.displayID),
                         title: "Display \(index + 1) (\(display.width)×\(display.height))",
                         size: CGSize(width: display.width, height: display.height))
        }
        let windows = content.windows
            .filter { $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width >= 120 && $0.frame.height >= 80 && !Self.isOwn($0.owningApplication) }
            .map { window -> ScreenTarget in
                let app = window.owningApplication?.applicationName ?? "Unknown app"
                let title = (window.title?.isEmpty == false) ? "\(app) — \(window.title!)" : app
                return ScreenTarget(kind: .window(window.windowID), title: title, size: window.frame.size)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return displays + windows
    }

    public func capture(_ target: ScreenTarget, region: CGRect?) async throws -> CGImage {
        let content = try await shareableContent()
        let filter: SCContentFilter
        switch target.kind {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw ScreenCaptureError.targetUnavailable }
            let own = content.applications.filter { Self.isOwn($0) }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw ScreenCaptureError.targetUnavailable }
            filter = SCContentFilter(desktopIndependentWindow: window)
        }

        let configuration = SCStreamConfiguration()
        let rect = filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        var captureRect = CGRect(origin: .zero, size: rect.size)
        if let region, region.width > 0.01, region.height > 0.01 {
            captureRect = CGRect(x: region.minX * rect.width, y: region.minY * rect.height,
                                 width: region.width * rect.width, height: region.height * rect.height)
            configuration.sourceRect = captureRect
        }
        configuration.width = max(1, Int(captureRect.width * scale))
        configuration.height = max(1, Int(captureRect.height * scale))
        configuration.showsCursor = false
        configuration.capturesAudio = false

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            if !Self.hasPermission { throw ScreenCaptureError.permissionDenied }
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }
    }
}

public extension CGImage {
    /// JPEG encoding used only for in-memory upload to an image-capable model. Never written to disk.
    func jpegData(maxDimension: CGFloat = 1600, quality: CGFloat = 0.7) -> Data? {
        let longest = CGFloat(max(width, height))
        let scale = min(1, maxDimension / longest)
        var image = self
        if scale < 1 {
            let w = Int(CGFloat(width) * scale), h = Int(CGFloat(height) * scale)
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let scaled = context.makeImage() else { return nil }
            image = scaled
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
