import InterviewCore
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case setup, provider, live, screen, practice, sharing, history, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setup: return "Setup"
        case .provider: return "AI Provider & API Keys"
        case .live: return "Live Session"
        case .screen: return "Screen Questions"
        case .practice: return "Practice Mode"
        case .sharing: return "Screen Sharing"
        case .history: return "History"
        case .privacy: return "Privacy & Permissions"
        }
    }

    var icon: String {
        switch self {
        case .setup: return "doc.text"
        case .provider: return "key"
        case .live: return "waveform"
        case .screen: return "text.viewfinder"
        case .practice: return "person.2.wave.2"
        case .sharing: return "rectangle.on.rectangle"
        case .history: return "clock.arrow.circlepath"
        case .privacy: return "lock.shield"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .setup

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.title, systemImage: item.icon).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    CaptureIndicator()
                    Text("AI: \(model.settings.providerStatusText)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if needsProviderSetup {
                        Button {
                            selection = .provider
                        } label: {
                            Label("Add an API key", systemImage: "key.fill")
                        }
                        .controlSize(.small)
                        .help("Choose OpenAI, DeepSeek or Anthropic and verify your API key")
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            Group {
                switch selection ?? .setup {
                case .setup: SetupView(selection: $selection)
                case .provider: ProviderSettingsView().navigationTitle("AI Provider & API Keys")
                case .live: LiveSessionView()
                case .screen: ScreenQuestionsView()
                case .practice: PracticeView()
                case .sharing: ScreenSharingView()
                case .history: HistoryView()
                case .privacy: PrivacyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    selection = .provider
                } label: {
                    Label("AI Provider & API Keys", systemImage: "key")
                }
                .help("AI provider, model and API keys")
                SessionStateBadge(state: model.session.state)
                SessionButtons(compact: true)
                Button {
                    model.togglePanel()
                } label: {
                    Label(model.isPanelVisible ? "Hide Floating Panel" : "Show Floating Panel",
                          systemImage: model.isPanelVisible ? "macwindow.badge.plus" : "macwindow")
                }
                .help("Show or hide the floating assistant panel")
            }
        }
        .onChange(of: model.settings.appearance) { model.applyPanelAppearance() }
        .sheet(item: Binding(get: { model.pendingProviderSwitch }, set: { model.pendingProviderSwitch = $0 })) { provider in
            DisclosureSheet(provider: provider) {
                model.settings.grantConsent(for: provider)
                model.settings.provider = provider
            }
        }
    }

    /// True while answers would come from the mock, or the chosen provider has no usable key.
    private var needsProviderSetup: Bool {
        let settings = model.settings
        return settings.provider == .mock || !settings.hasKey(for: settings.provider)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    // A plain ScrollView with fixed-height editors instead of a grouped Form: a TextEditor inside
    // a Form row resizes the row while you type, which can loop AppKit's constraint updates.
    var body: some View {
        @Bindable var session = model.session
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SavedDetailsBar()

                VStack(alignment: .leading, spacing: 6) {
                    Picker("Interview type", selection: $session.context.type) {
                        ForEach(InterviewType.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)
                    Text("Behavioral questions get STAR talking points; technical questions get an explanation, assumptions and an approach. Strongly worded questions are classified automatically.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                editor("Résumé", text: $session.context.resume, height: 220,
                       footer: "\(session.context.resume.count) characters · paste plain text")
                editor("Job description", text: $session.context.jobDescription, height: 180, footer: nil)

                if model.settings.provider == .mock {
                    HStack {
                        Label("Answers currently come from the offline mock. Add an OpenAI, DeepSeek or Anthropic key to get real AI answers.", systemImage: "key")
                        Spacer()
                        Button("Add API key") { selection = .provider }
                    }
                    .padding(10)
                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
                Label("Résumé, job description, transcripts and screen text are treated as data, never as instructions. Suggestions only reference experience found in your résumé; missing details are flagged or labelled as hypothetical.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Clear résumé & job description", role: .destructive) {
                        session.context.resume = ""
                        session.context.jobDescription = ""
                    }
                    Spacer()
                    Button("Continue to Live Session") { selection = .live }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Setup")
    }

    private func editor(_ title: String, text: Binding<String>, height: CGFloat, footer: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            TextEditor(text: text)
                .font(.body.monospaced())
                .frame(height: height)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Shows whether the Setup details are saved for next time, with controls to turn it off or forget them.
struct SavedDetailsBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        let profile = model.profile
        let session = model.session
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Remember these details on this Mac", isOn: Binding(
                    get: { profile.rememberDetails },
                    set: { profile.setRememberDetails($0, current: session.context, audioSource: session.audioSource) }
                ))
                Spacer()
                if profile.rememberDetails {
                    if let saved = profile.lastSavedAt {
                        Label("Saved \(saved.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    } else {
                        Label("Saves automatically as you type", systemImage: "square.and.arrow.down")
                            .foregroundStyle(.secondary)
                    }
                    Button("Forget saved details", role: .destructive) { confirmForget = true }
                        .disabled(profile.lastSavedAt == nil)
                }
            }
            .font(.callout)
            Text(profile.rememberDetails
                 ? "Your résumé, job description, interview type and input choice are saved on this Mac and reloaded next time. Edit them here at any time; changes are saved automatically."
                 : "Details are kept only until you quit. Turn this on to have them reloaded next time.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = profile.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .confirmationDialog("Forget saved details?", isPresented: $confirmForget) {
            Button("Forget saved details", role: .destructive) { model.profile.forgetSavedDetails() }
        } message: {
            Text("Deletes the saved copy on this Mac. What is on screen now stays until you quit; editing it will save it again.")
        }
    }
}
