import AppKit
import InterviewCore
import SwiftUI

/// Hosts the compact assistant in its own floating, resizable `NSPanel`.
///
/// Being a separate window lets the user share only a specific window (e.g. the mock-interview
/// call) in a screen-sharing app. The panel deliberately does NOT set `sharingType = .none` or use
/// any other technique to hide itself from capture: if the user shares their entire display,
/// the panel can be visible to viewers. See the Screen Sharing section in the app.
@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private unowned let model: AppModel

    init(model: AppModel) {
        self.model = model
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.title = "Interview Assistant"
        panel.sharingType = .none
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.minSize = NSSize(width: 300, height: 280)
        panel.delegate = self
        let hostingView = NSHostingView(rootView: FloatingPanelView().environment(model))
        // Don't let SwiftUI content drive the panel's size constraints. With the default sizing
        // options, content whose height changes while streaming can keep re-triggering AppKit's
        // update-constraints pass until it throws "more Update Constraints in Window passes than
        // there are views", the exception recorded in crash.log.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.center()
        panel.setFrameAutosaveName("AIInterviewAssistant.FloatingPanel")
        applyAppearance()
    }

    func show() {
        applyAppearance()
        panel.orderFrontRegardless()
        model.isPanelVisible = true
    }

    func hide() {
        panel.orderOut(nil)
        model.isPanelVisible = false
    }

    func applyAppearance() {
        panel.appearance = model.settings.appearance.nsAppearance
    }

    func windowWillClose(_ notification: Notification) {
        model.isPanelVisible = false
    }
}
