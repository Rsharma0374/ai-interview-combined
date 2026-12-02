import InterviewCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ProviderSettingsView().tabItem { Label("AI Provider", systemImage: "sparkles") }
            AppearanceSettingsView().tabItem { Label("Appearance", systemImage: "textformat.size") }
            ShortcutSettingsView().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            AudioSettingsView().tabItem { Label("Audio & Privacy", systemImage: "waveform") }
        }
        .frame(minWidth: 640, idealWidth: 680, minHeight: 600, idealHeight: 680)
    }
}

struct ProviderSettingsView: View {
    @Environment(AppModel.self) private var model
    /// The provider being configured (may differ from the active one until the user switches).
    @State private var editingProvider: AIProviderKind = .anthropic
    @State private var keyInput = ""
    @State private var showKey = false
    @State private var lastResult: KeyVerificationResult?
    @State private var keyError: String?
    @State private var disclosureFor: AIProviderKind?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Active provider") {
                Picker("Generate answers with", selection: Binding(
                    get: { settings.provider },
                    set: { newValue in
                        // Switching to an external provider always requires its disclosure first.
                        if settings.hasConsented(to: newValue) { settings.provider = newValue } else { disclosureFor = newValue }
                    }
                )) {
                    ForEach(AIProviderKind.allCases) { Text($0.displayName).tag($0) }
                }
                if settings.provider == .mock {
                    Text("The mock provider works offline with template answers, so you can try the app without an API key. Nothing is sent anywhere.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !settings.hasKey(for: settings.provider) {
                    Label("No key stored for \(settings.provider.shortName). Add and verify one below.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            Section {
                Picker("Configure", selection: $editingProvider) {
                    ForEach(AppSettings.externalProviders) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: editingProvider) { keyInput = ""; lastResult = nil; keyError = nil; showKey = false }

                HStack {
                    Picker("Model", selection: Binding(
                        get: { settings.model(for: editingProvider) },
                        set: { settings.setModel($0, for: editingProvider) }
                    )) {
                        let models = settings.availableModels(for: editingProvider)
                        let current = settings.model(for: editingProvider)
                        ForEach(models.contains(current) ? models : [current] + models, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Custom model ID", text: Binding(
                        get: { settings.model(for: editingProvider) },
                        set: { settings.setModel($0, for: editingProvider) }
                    ))
                    .frame(width: 170)
                }
                if editingProvider == .anthropic {
                    Picker("Effort", selection: $settings.effort) {
                        ForEach(AppSettings.effortLevels, id: \.self) { Text($0).tag($0) }
                    }
                }
                TextField("API base URL (HTTPS)", text: Binding(
                    get: { settings.baseURLString(for: editingProvider) },
                    set: { settings.setBaseURL($0, for: editingProvider) }
                ))
                .font(.caption.monospaced())
            } header: {
                Text(editingProvider.displayName)
            }

            Section("API key") {
                HStack {
                    Group {
                        if showKey {
                            TextField(keyPlaceholder(settings), text: $keyInput)
                        } else {
                            SecureField(keyPlaceholder(settings), text: $keyInput)
                        }
                    }
                    .font(.body.monospaced())
                    .onChange(of: keyInput) { lastResult = nil }
                    Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .help(showKey ? "Hide key" : "Show key")
                }

                HStack {
                    Button("Verify & Save") { Task { await verifyAndSave() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty || settings.verifyingProvider != nil)
                    Button("Reverify stored key") {
                        Task {
                            lastResult = await settings.reverifyStoredKey(for: editingProvider)
                            if lastResult?.isVerified == true { offerToUse(editingProvider) }
                        }
                    }
                        .disabled(!settings.hasKey(for: editingProvider) || settings.verifyingProvider != nil)
                    Button("Delete key", role: .destructive) {
                        do { try settings.deleteKey(for: editingProvider); lastResult = nil; keyError = nil }
                        catch { keyError = error.localizedDescription }
                    }
                    .disabled(!settings.hasKey(for: editingProvider))
                    Spacer()
                    if settings.verifyingProvider == editingProvider {
                        ProgressView().controlSize(.small)
                        Text("Verifying…").font(.caption)
                    }
                }

                Toggle("Include a tiny test request (detects missing credit and confirms unlisted models)", isOn: $settings.includeVerificationTestRequest)
                Text(ProviderKeyVerifier.costDisclosure(for: editingProvider, includeTestRequest: settings.includeVerificationTestRequest))
                    .font(.caption).foregroundStyle(.secondary)

                if let lastResult {
                    ResultView(title: lastResult.title, detail: lastResult.detail, ok: lastResult.isVerified,
                               footnote: lastResult.isVerified || keyInput.isEmpty ? nil : "The new key was not saved. Any previously stored key is unchanged.")
                } else if let stored = settings.verification(for: editingProvider), settings.hasKey(for: editingProvider) {
                    ResultView(title: stored.title, detail: stored.detail, ok: stored.verified && stored.model == settings.model(for: editingProvider),
                               footnote: stored.model == settings.model(for: editingProvider)
                                ? "Stored key last checked \(stored.checkedAt.formatted(date: .abbreviated, time: .shortened)) for \(stored.model)."
                                : "Verified for \(stored.model). Reverify to check \(settings.model(for: editingProvider)).")
                } else if settings.hasKey(for: editingProvider) {
                    Label("A key is stored but has not been verified.", systemImage: "questionmark.circle").font(.caption)
                }
                if let keyError { Text(keyError).font(.caption).foregroundStyle(.red) }
                if settings.hasKey(for: editingProvider) && settings.provider != editingProvider {
                    HStack {
                        Label("Answers currently come from \(settings.provider == .mock ? "the offline mock" : settings.provider.shortName).",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        Button("Use \(editingProvider.shortName) for answers") {
                            if settings.hasConsented(to: editingProvider) { settings.provider = editingProvider } else { disclosureFor = editingProvider }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .font(.callout)
                } else if settings.provider == editingProvider {
                    Label("\(editingProvider.shortName) is generating your answers.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout)
                }
                Text("Keys are stored only in the macOS Keychain and are sent only to \(settings.baseURL(for: editingProvider).host ?? "the provider").")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            AnswerStyleSection()

            Section("Data sharing") {
                if settings.hasConsented(to: editingProvider) {
                    Text("You have reviewed the data-sharing disclosure for \(editingProvider.shortName).").font(.caption)
                    Button("Revoke") { settings.revokeConsent(for: editingProvider) }
                } else {
                    Button("Review what is sent to \(editingProvider.shortName)…") { disclosureFor = editingProvider }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if settings.provider.sendsDataExternally { editingProvider = settings.provider }
        }
        .sheet(item: $disclosureFor) { provider in
            DisclosureSheet(provider: provider) {
                settings.grantConsent(for: provider)
                settings.provider = provider
                editingProvider = provider
            }
        }
    }

    private func keyPlaceholder(_ settings: AppSettings) -> String {
        settings.hasKey(for: editingProvider) ? "Key stored in Keychain. Enter a new key to replace it." : "Paste your \(editingProvider.shortName) API key"
    }

    /// After a key verifies, answers should actually come from that provider. When the offline mock is
    /// active, switch to it, showing the data-sharing disclosure first if it hasn't been accepted.
    /// When another real provider is active, leave it; the "Use … for answers" button below lets the user switch.
    private func offerToUse(_ provider: AIProviderKind) {
        let settings = model.settings
        guard settings.provider == .mock else { return }
        if settings.hasConsented(to: provider) { settings.provider = provider } else { disclosureFor = provider }
    }

    private func verifyAndSave() async {
        keyError = nil
        do {
            let result = try await model.settings.verifyAndSaveKey(keyInput, for: editingProvider)
            lastResult = result
            if result.isVerified {
                keyInput = ""
                showKey = false
                offerToUse(editingProvider)
            }
        } catch {
            keyError = error.localizedDescription
        }
    }
}

private struct ResultView: View {
    let title: String
    let detail: String
    let ok: Bool
    let footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: ok ? "checkmark.seal.fill" : "xmark.octagon.fill")
                .foregroundStyle(ok ? .green : .red)
                .font(.callout.bold())
            if !detail.isEmpty { Text(detail).font(.caption).fixedSize(horizontal: false, vertical: true) }
            if let footnote { Text(footnote).font(.caption2).foregroundStyle(.secondary) }
        }
    }
}

struct DisclosureSheet: View {
    let provider: AIProviderKind
    let onAccept: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Before enabling \(provider.displayName)").font(.title2.bold())
            Text(DataDisclosure.externalProvider(provider))
            Text("Only use this where AI assistance is permitted. The app never switches to another provider on its own. You can revoke this at any time in Settings.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("I understand, enable") { onAccept(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

struct AppearanceSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: settings.appearance) { model.applyPanelAppearance() }

            Slider(value: $settings.fontSize, in: 10...28, step: 1) {
                Text("Text size: \(Int(settings.fontSize)) pt")
            }
            Text("Sample suggestion text at the current size.")
                .font(.system(size: settings.fontSize))
                .foregroundStyle(.secondary)
            Text("The floating panel can be resized by dragging its edges; its position and size are remembered.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct ShortcutSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRow(action: action, binding: Binding(
                        get: { settings.shortcuts[action] ?? ShortcutBinding.defaults[action]! },
                        set: { settings.shortcuts[action] = $0 }
                    ))
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let conflict = conflictMessage(settings.shortcuts) {
                        Label(conflict, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    Text("Shortcuts are menu shortcuts (Session menu) and work while the app is active. Each needs a single key plus ⌘, ⌥ or ⌃.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            Button("Restore defaults") { settings.resetShortcuts() }
        }
        .formStyle(.grouped)
    }

    private func conflictMessage(_ shortcuts: [ShortcutAction: ShortcutBinding]) -> String? {
        let grouped = Dictionary(grouping: shortcuts.filter { $0.value.isValid }, by: { $0.value.displayString.lowercased() })
        guard let duplicate = grouped.first(where: { $0.value.count > 1 }) else { return nil }
        return "\(duplicate.value.first!.value.displayString) is assigned to more than one action."
    }
}

struct ShortcutRow: View {
    let action: ShortcutAction
    @Binding var binding: ShortcutBinding

    var body: some View {
        HStack {
            Text(action.displayName)
            Spacer()
            Toggle("⌃", isOn: $binding.control).toggleStyle(.button)
            Toggle("⌥", isOn: $binding.option).toggleStyle(.button)
            Toggle("⇧", isOn: $binding.shift).toggleStyle(.button)
            Toggle("⌘", isOn: $binding.command).toggleStyle(.button)
            TextField("Key", text: Binding(
                get: { binding.key },
                set: { binding.key = String($0.suffix(1)).lowercased() }
            ))
            .frame(width: 36)
            .multilineTextAlignment(.center)
            Text(binding.isValid ? binding.displayString : "Invalid")
                .font(.caption.monospaced())
                .foregroundStyle(binding.isValid ? Color.secondary : Color.red)
                .frame(width: 60, alignment: .trailing)
        }
    }
}

struct AudioSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmCloudSpeech = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Transcription") {
                Text("Speech is transcribed by Apple's Speech framework, separately from the AI provider; no OpenAI, DeepSeek or Claude key is used for speech. On-device recognition is always used when this Mac supports it for the selected language.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Allow Apple server-based recognition when on-device is unavailable", isOn: Binding(
                    get: { settings.allowCloudSpeech },
                    set: { if $0 { confirmCloudSpeech = true } else { settings.allowCloudSpeech = false } }
                ))
                Text(DataDisclosure.speech).font(.caption).foregroundStyle(.secondary)
                TextField("Speech language (locale identifier)", text: $settings.speechLocaleIdentifier)
                Text("For example en-US, en-GB, en-IN. Takes effect next time capture starts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Question detection") {
                Toggle("Detect questions in the transcript", isOn: $settings.autoDetectQuestions)
                Picker("When a spoken question is detected", selection: $settings.audioAnswerMode) {
                    ForEach(AnswerMode.allCases) { Text($0.displayName).tag($0) }
                }
                Text("A question is complete when the speaker pauses (about 1.4 s) and the utterance reads as a question. Partial transcripts never trigger answers, and repeats of the same question within 2 minutes are ignored.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert("Allow cloud transcription?", isPresented: $confirmCloudSpeech) {
            Button("Allow") { settings.allowCloudSpeech = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When on-device recognition is not available, captured audio will be sent to Apple for transcription under Apple's privacy policy. No extra credentials are required.")
        }
    }
}

/// Purpose and length of generated answers. Applies to every provider.
struct AnswerStyleSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Section {
            Picker("Format", selection: $settings.answerStyle.format) {
                ForEach(AnswerFormat.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(settings.answerStyle.format.summary).font(.caption).foregroundStyle(.secondary)

            Picker("Purpose", selection: $settings.answerStyle.purpose) {
                ForEach(AnswerPurpose.allCases) { Text($0.displayName).tag($0) }
            }
            if settings.answerStyle.purpose == .custom {
                TextField("Describe the purpose, e.g. “Senior Android interviews at fintech companies”",
                          text: Binding(
                            get: { settings.answerStyle.customPurpose },
                            set: { settings.answerStyle.customPurpose = String($0.prefix(AnswerStyle.maxCustomPurposeCharacters)) }
                          ), axis: .vertical)
                    .lineLimit(1...3)
                Text("\(settings.answerStyle.customPurpose.count)/\(AnswerStyle.maxCustomPurposeCharacters) characters")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(settings.answerStyle.purpose.instruction).font(.caption).foregroundStyle(.secondary)
            }

            AnswerLengthPicker()
            Text(settings.answerStyle.length.summary).font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Answer style")
        } footer: {
            Text("Applies to every provider. The purpose shapes tone and focus but never overrides the app's rules: answers stay grounded in your résumé and never invent experience. Practice feedback keeps its fixed scoring format.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Segmented answer-length control, reused in Live Session and the floating panel.
struct AnswerLengthPicker: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        @Bindable var settings = model.settings
        Picker(compact ? "Length" : "Answer length", selection: $settings.answerStyle.length) {
            ForEach(AnswerLength.allCases) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.segmented)
        .help(settings.answerStyle.length.summary)
    }
}
