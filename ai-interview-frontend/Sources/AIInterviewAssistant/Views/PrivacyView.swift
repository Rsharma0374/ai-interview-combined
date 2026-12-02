import InterviewCore
import SwiftUI

/// Shared text describing exactly what leaves the device. Shown before a provider is enabled.
enum DataDisclosure {
    static func externalProvider(_ provider: AIProviderKind) -> String {
        """
        When \(provider.displayName) is enabled, each answer suggestion, practice question and practice \
        feedback request sends the following over HTTPS to \(provider.defaultBaseURL.host ?? "the provider") \
        (or the base URL you configure):
        • your résumé text and job description (up to the app's length limits),
        • the question, and up to the last 8 transcript lines (for suggestions),
        • your practice answer (for feedback),
        • a screenshot of the selected screen area, only if you separately allow screenshots and the model accepts images.
        Audio is never sent to the AI provider. The provider's own data-retention and usage policies apply. \
        Your API key is stored in the macOS Keychain and sent only to this provider.
        """
    }

    static let screen = """
    Screen questions: captures of the window, display or region you choose are processed on this Mac \
    with Apple Vision OCR. Only the extracted question text is sent to the AI provider, unless you allow \
    screenshots for an image-capable model. Captures are kept in memory only and never saved.
    """

    static let speech = """
    Live transcription uses Apple's Speech framework, on-device whenever supported. If on-device \
    recognition is unavailable and you allow cloud transcription, audio is sent to Apple for recognition, \
    under Apple's privacy policy. No additional credentials are needed.
    """
}

struct PrivacyView: View {
    @Environment(AppModel.self) private var model
    @State private var refresh = 0

    var body: some View {
        Form {
            Section("Where your data goes") {
                LabeledContent("AI provider", value: model.settings.provider.displayName)
                if model.settings.provider == .mock {
                    Text("The mock provider runs entirely on this Mac. Nothing is sent anywhere.")
                        .foregroundStyle(.secondary)
                }
                if model.settings.provider.sendsDataExternally {
                    Text(DataDisclosure.externalProvider(model.settings.provider)).font(.callout).foregroundStyle(.secondary)
                }
                Text(DataDisclosure.screen).font(.callout).foregroundStyle(.secondary)
                Text(DataDisclosure.speech).font(.callout).foregroundStyle(.secondary)
                Text("Session history stays in memory unless you turn on saving in History. Exports are written only where you choose.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("Permissions") {
                permissionRow("Microphone", status: PermissionInfo.microphone, pane: "Privacy_Microphone",
                              note: "Needed for microphone transcription and dictation.")
                permissionRow("Speech Recognition", status: PermissionInfo.speech, pane: "Privacy_SpeechRecognition",
                              note: "Needed to turn audio into text.")
                permissionRow("Screen & System Audio Recording", status: PermissionInfo.screenRecording, pane: "Privacy_ScreenCapture",
                              note: "Needed for Screen Questions and the experimental system-audio input. macOS may require relaunching after granting.")
                Button("Refresh status") { refresh += 1 }
            }
            .id(refresh)

            Section("Capture behaviour") {
                Text("• A red indicator in the sidebar, toolbar and floating panel shows whenever audio is being captured; a purple one shows screen capture or monitoring.")
                Text("• Pause and Stop end audio capture and screen monitoring immediately. Queued answers finish on Pause and are cancelled on Stop.")
                Text("• macOS also shows its own microphone / screen-recording indicator in the menu bar.")
            }
            .font(.callout)
        }
        .formStyle(.grouped)
        .navigationTitle("Privacy & Permissions")
    }

    private func permissionRow(_ title: String, status: PermissionInfo.Status, pane: String, note: String) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(status.rawValue).foregroundStyle(status == .granted ? .green : (status == .denied ? .red : .secondary))
            Button("Open Settings") { PermissionInfo.openSettings(pane) }
        }
    }
}
