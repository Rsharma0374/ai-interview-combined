import AppKit
import InterviewCore
import SwiftUI

@main
struct AIInterviewAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("AI Interview Assistant", id: "main") {
            MainView()
                .environment(model)
                .preferredColorScheme(model.settings.appearance.colorScheme)
                .frame(minWidth: 880, minHeight: 580)
                .onAppear { appDelegate.model = model }
        }
        .commands { SessionCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(model.settings.appearance.colorScheme)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (`swift run`) so the app gets a Dock icon and menu bar.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Make sure capture is released before exit.
        MainActor.assumeIsolated {
            model?.pauseSession()
            model?.practice.stopDictation()
            model?.profile.flush() // save any edit made just before quitting
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Root object shared by all windows.
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let history: HistoryStore
    let session: SessionViewModel
    let practice: PracticeViewModel
    let screen: ScreenMonitorViewModel
    let profile: ProfileStore
    var isPanelVisible = false
    /// A provider the user chose to switch to but whose data-sharing disclosure is still pending.
    var pendingProviderSwitch: AIProviderKind?

    @ObservationIgnored private var panelController: FloatingPanelController?

    init() {
        let settings = AppSettings()
        let history = HistoryStore()
        let session = SessionViewModel(settings: settings, history: history)
        self.settings = settings
        self.history = history
        self.session = session
        self.practice = PracticeViewModel(settings: settings, history: history, contextProvider: { [unowned session] in session.context })
        self.screen = ScreenMonitorViewModel(session: session, settings: settings)

        // Restore the details saved last time, then keep saving edits automatically.
        let profile = ProfileStore()
        self.profile = profile
        if let saved = profile.load() {
            session.context = saved.context
            session.audioSource = saved.audioSource
        }
        session.onDetailsChange = { [unowned profile] context, source in
            profile.scheduleSave(context, audioSource: source)
        }
    }

    /// Pausing the session also stops screen monitoring, so no capture continues unnoticed.
    func pauseSession() {
        session.pause()
        screen.stopMonitoring()
    }

    func stopSession() {
        screen.stopMonitoring()
        session.stop()
    }

    /// Switches answer generation to `provider`. If its data-sharing disclosure hasn't been accepted,
    /// the disclosure is shown first (MainView presents it); nothing is sent until the user accepts.
    func useProvider(_ provider: AIProviderKind) {
        if settings.hasConsented(to: provider) {
            settings.provider = provider
        } else {
            pendingProviderSwitch = provider
        }
    }

    /// An external provider with a stored key (verified ones first), offered when answers come from the mock.
    var providerReadyToUse: AIProviderKind? { settings.providerWithStoredKey }

    func togglePanel() {
        if panelController == nil { panelController = FloatingPanelController(model: self) }
        isPanelVisible ? panelController?.hide() : panelController?.show()
    }

    func applyPanelAppearance() { panelController?.applyAppearance() }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .startOrResume: session.start()
        case .pause: pauseSession()
        case .stop: stopSession()
        case .togglePanel: togglePanel()
        case .increaseFont: settings.adjustFont(by: 1)
        case .decreaseFont: settings.adjustFont(by: -1)
        }
    }
}

struct SessionCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Session") {
            ForEach(ShortcutAction.allCases) { action in
                Button(action.displayName) { model.perform(action) }
                    .shortcut(model.settings.shortcuts[action])
                    .disabled(!isEnabled(action))
                if action == .stop || action == .togglePanel { Divider() }
            }
        }
    }

    private func isEnabled(_ action: ShortcutAction) -> Bool {
        switch action {
        case .startOrResume: return model.session.state != .running
        case .pause: return model.session.state == .running
        case .stop: return model.session.canStop
        default: return true
        }
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

extension ShortcutBinding {
    var modifiers: EventModifiers {
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if shift { m.insert(.shift) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        return m
    }
}

extension View {
    @ViewBuilder
    func shortcut(_ binding: ShortcutBinding?) -> some View {
        if let binding, binding.isValid, let character = binding.key.lowercased().first {
            keyboardShortcut(KeyEquivalent(character), modifiers: binding.modifiers)
        } else {
            self
        }
    }
}
