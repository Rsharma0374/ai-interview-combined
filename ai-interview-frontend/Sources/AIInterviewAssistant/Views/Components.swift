import AppKit
import AVFoundation
import InterviewCore
import Speech
import SwiftUI

/// Renders the simple markdown the prompts ask for (bold, italics, line breaks).
struct MarkdownText: View {
    let text: String

    var body: some View {
        Text(Self.attributed(text))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// Always-visible indicator of what is being captured (audio and screen).
struct CaptureIndicator: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            audioIndicator
            if model.screen.isActive {
                Divider().frame(height: 10)
                Image(systemName: "rectangle.dashed.badge.record").foregroundStyle(.purple)
                Text(model.screen.isMonitoring ? "Screen monitoring" : "Capturing screen").bold()
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var audioIndicator: some View {
        let session = model.session
        HStack(spacing: 6) {
            if session.isStartingCapture {
                ProgressView().controlSize(.small)
                Text("Starting capture… allow the macOS permission prompt if shown")
            } else if let source = session.activeCaptureSource {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(label(for: source)).bold()
            } else if model.practice.isDictating {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text("Mic live (dictation)").bold()
            } else if !model.screen.isActive {
                Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 9, height: 9)
                Text("Not capturing").foregroundStyle(.secondary)
            }
        }
    }

    private func label(for source: TranscriptSource) -> String {
        switch source {
        case .microphone: return "Mic live"
        case .systemAudio: return "System audio live"
        case .simulated: return "Demo transcript running"
        case .typed: return "Typed"
        case .screen: return "Screen"
        }
    }
}

struct SessionStateBadge: View {
    let state: SessionState

    var body: some View {
        Text(text)
            .font(.caption.bold())
            .frame(width: 58) // fixed width: avoids toolbar re-layout when the state changes
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private var text: String {
        switch state {
        case .idle: return "Ready"
        case .running: return "Running"
        case .paused: return "Paused"
        case .stopped: return "Ended"
        }
    }

    private var color: Color {
        switch state {
        case .idle: return .secondary
        case .running: return .green
        case .paused: return .orange
        case .stopped: return .secondary
        }
    }
}

/// Start / pause / stop buttons used in the main window and floating panel.
struct SessionButtons: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        let session = model.session
        HStack(spacing: 8) {
            Button {
                session.start()
            } label: {
                Label(session.state == .paused ? "Resume" : "Start", systemImage: "play.fill")
            }
            .disabled(session.state == .running)

            Button { model.pauseSession() } label: { Label("Pause", systemImage: "pause.fill") }
                .disabled(session.state != .running)

            Button(role: .destructive) { model.stopSession() } label: { Label("Stop", systemImage: "stop.fill") }
                .disabled(!session.canStop)
        }
        .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
        .controlSize(compact ? .small : .regular)
    }
}

struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct SuggestionCard: View {
    @Environment(AppModel.self) private var model
    let suggestion: Suggestion
    var fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(suggestion.question)
                    .font(.system(size: fontSize, weight: .semibold))
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                SourceBadge(source: suggestion.source)
                Text(suggestion.category.displayName)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
            }
            if let provider = suggestion.providerLabel {
                Text(provider + (suggestion.includedScreenshot ? " · screenshot sent" : ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }

            if !suggestion.text.isEmpty {
                MarkdownText(text: suggestion.text)
                    .font(.system(size: fontSize))
            }

            HStack(spacing: 10) {
                switch suggestion.status {
                case .queued:
                    Image(systemName: "clock").foregroundStyle(.secondary)
                    Text("Queued").foregroundStyle(.secondary)
                    Button("Cancel") { model.session.cancelSuggestion(suggestion.id) }
                case .streaming:
                    ProgressView().controlSize(.small)
                    Text("Generating…").foregroundStyle(.secondary)
                    Button("Cancel") { model.session.cancelSuggestion(suggestion.id) }
                case .complete:
                    Button("Copy") { copy(suggestion.text) }
                case .cancelled:
                    Text("Cancelled").foregroundStyle(.secondary)
                    Button("Retry") { model.session.retrySuggestion(suggestion.id) }
                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Retry") { model.session.retrySuggestion(suggestion.id) }
                }
                Spacer()
                Button { model.session.deleteSuggestion(suggestion.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this suggestion")
            }
            .font(.caption)
            .buttonStyle(.link)
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.link)
        }
        .font(.callout)
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Snapshot of privacy permissions and links to the relevant System Settings panes.
enum PermissionInfo {
    enum Status: String { case granted = "Granted", denied = "Denied", notRequested = "Not requested yet", unknown = "Unknown" }

    static var microphone: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notRequested
        @unknown default: return .unknown
        }
    }

    static var speech: Status {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notRequested
        @unknown default: return .unknown
        }
    }

    static var screenRecording: Status { CGPreflightScreenCaptureAccess() ? .granted : .notRequested }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct SourceBadge: View {
    let source: TranscriptSource

    var body: some View {
        Label(source.label, systemImage: icon)
            .font(.caption2.bold())
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .help("Question source: \(source.label)")
    }

    private var icon: String {
        switch source {
        case .microphone: return "mic"
        case .systemAudio: return "speaker.wave.2"
        case .simulated: return "theatermasks"
        case .typed: return "keyboard"
        case .screen: return "text.viewfinder"
        }
    }
}

/// One-line status: provider/model, input, capture and generation state.
struct StatusStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.settings
        let session = model.session
        HStack(spacing: 14) {
            Label {
                Text(settings.providerStatusText)
            } icon: {
                Image(systemName: settings.provider == .mock || settings.isVerified(settings.provider) ? "checkmark.seal" : "exclamationmark.triangle")
                    .foregroundStyle(settings.provider == .mock || settings.isVerified(settings.provider) ? Color.green : Color.orange)
            }
            .help(settings.provider == .mock || settings.isVerified(settings.provider) ? "AI provider" : "Key not verified for this model. Verify it in Settings › AI Provider.")
            Label(inputText(session), systemImage: "waveform")
            Label(session.generationStatusText, systemImage: session.streamingCount > 0 ? "ellipsis.bubble.fill" : "bubble.left")
            if !session.pendingQuestions.isEmpty {
                Label("\(session.pendingQuestions.count) to review", systemImage: "tray.full").foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func inputText(_ session: SessionViewModel) -> String {
        var text = session.audioSource.displayName
        if let mode = session.recognitionDescription { text += " · \(mode)" }
        return text
    }
}

/// Review Before Answering: detected questions wait here to be edited, answered or dismissed.
struct PendingQuestionsList: View {
    @Environment(AppModel.self) private var model
    var compact = false
    var sourceFilter: TranscriptSource? = nil

    var body: some View {
        let session = model.session
        let items = session.pendingQuestions.filter { sourceFilter == nil || $0.source == sourceFilter }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Review detected questions", systemImage: "tray.full").font(compact ? .caption.bold() : .headline)
                    Spacer()
                    if items.count > 1 {
                        Button("Dismiss all") { items.forEach { session.dismissPendingQuestion($0.id) } }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                ForEach(items) { item in
                    PendingQuestionRow(item: item, compact: compact)
                }
            }
            .padding(10)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct PendingQuestionRow: View {
    @Environment(AppModel.self) private var model
    let item: PendingQuestion
    var compact: Bool

    var body: some View {
        let session = model.session
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SourceBadge(source: item.source)
                if item.image != nil { Label("Screenshot attached", systemImage: "photo").font(.caption2).foregroundStyle(.secondary) }
                Spacer()
                Text(item.detectedAt.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
            }
            // Fixed height: a growing editor inside a scroll view can cause layout feedback loops.
            TextEditor(text: Binding(get: { item.text }, set: { session.updatePendingQuestion(item.id, text: $0) }))
                .font(.system(size: model.settings.fontSize))
                .frame(height: compact ? 54 : 70)
                .scrollContentBackground(.hidden)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Answer") { session.answerPendingQuestion(item.id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Dismiss") { session.dismissPendingQuestion(item.id) }
            }
            .controlSize(.small)
        }
    }
}

/// Shown wherever answers appear while the offline mock is active, so mock answers are never mistaken
/// for AI answers. Offers a one-click switch to a provider whose key is already stored.
struct MockProviderBanner: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        if model.settings.provider == .mock {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if let ready = model.providerReadyToUse {
                    Text(compact ? "Mock answers, not AI." : "Answers come from the offline mock, not AI. Your \(ready.shortName) key is saved.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Use \(ready.shortName)") { model.useProvider(ready) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text(compact ? "Mock answers, not AI." : "Answers come from the offline mock, not AI. Add an API key to get real answers.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !compact { SettingsLink { Text("Add API key") } }
                }
            }
            .font(compact ? .caption : .callout)
            .controlSize(compact ? .small : .regular)
            .padding(compact ? 6 : 10)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
