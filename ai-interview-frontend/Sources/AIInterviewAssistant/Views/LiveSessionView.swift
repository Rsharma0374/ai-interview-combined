import InterviewCore
import SwiftUI

struct LiveSessionView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var questionFocused: Bool

    var body: some View {
        @Bindable var session = model.session
        @Bindable var settings = model.settings
        VStack(spacing: 12) {
            controls(session, settings: settings)
            StatusStrip().frame(maxWidth: .infinity, alignment: .leading)
            MockProviderBanner()

            if let error = session.errorMessage {
                ErrorBanner(message: error) { session.errorMessage = nil }
            }

            // Plain HStack instead of HSplitView: an NSSplitView hosting SwiftUI panes whose content
            // changes size during streaming is a known trigger for constraint-update loops.
            HStack(alignment: .top, spacing: 12) {
                TranscriptList()
                    .frame(minWidth: 260, maxWidth: 420)
                VStack(spacing: 10) {
                    ScrollView {
                        PendingQuestionsList()
                    }
                    .frame(maxHeight: session.pendingQuestions.isEmpty ? 0 : 260)
                    SuggestionList()
                }
                .frame(minWidth: 320, maxWidth: .infinity)
            }

            HStack {
                TextField("Type an interview question and press Return", text: $session.typedQuestion, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .focused($questionFocused)
                    .onSubmit { session.submitTypedQuestion() }
                Button("Suggest answer") { session.submitTypedQuestion() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.typedQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .navigationTitle("Live Session")
        .onAppear { questionFocused = true }
    }

    @ViewBuilder
    private func controls(_ session: SessionViewModel, settings: AppSettings) -> some View {
        @Bindable var session = session
        @Bindable var settings = settings
        HStack(spacing: 12) {
            SessionButtons()
            Divider().frame(height: 20)
            Picker("Input", selection: $session.audioSource) {
                ForEach(AudioSource.allCases) { Text($0.displayName).tag($0) }
            }
            .frame(maxWidth: 270)
            .disabled(session.state == .running)
            .help("Change the input while the session is paused or stopped")
            Picker("Detected questions", selection: $settings.audioAnswerMode) {
                ForEach(AnswerMode.allCases) { Text($0.displayName).tag($0) }
            }
            .frame(maxWidth: 300)
            .help("Review Before Answering lets you edit or dismiss a detected question before it is sent to the AI provider.")
            AnswerLengthPicker(compact: true)
                .frame(maxWidth: 300)
            Spacer()
            CaptureIndicator()
        }
        if session.audioSource != .typedOnly && settings.audioAnswerMode == .review {
            Label("Spoken questions wait in the review list until you click Answer. Choose Auto-answer to have the AI answer as soon as the interviewer finishes speaking.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if (session.audioSource == .microphone || session.audioSource == .systemAudio) && !AudioTranscriptionPipeline.isRunningAsAppBundle {
            Label("Voice input only works when the app runs as “AI Interview Assistant.app” (./scripts/run-app.sh). Started with swift run or from VS Code, macOS blocks microphone and speech access.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if session.audioSource == .systemAudio {
            Text("System audio uses ScreenCaptureKit and needs Screen & System Audio Recording permission (macOS 14+). If it is unavailable, use the microphone or typed questions.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TranscriptList: View {
    @Environment(AppModel.self) private var model
    @State private var editingID: UUID?
    @State private var editText = ""

    var body: some View {
        let session = model.session
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Transcript").font(.headline)
                Spacer()
                Button("Clear") { session.clearTranscript() }
                    .buttonStyle(.link)
                    .disabled(session.transcript.isEmpty)
            }
            // ScrollView + LazyVStack rather than List: avoids NSTableView-hosted rows re-measuring
            // multi-line text during constraint updates.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if session.transcript.isEmpty && session.livePartial == nil {
                            Text("Start a session with an audio input, or type a question below.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(session.transcript) { segment in
                            row(segment, session: session).id(segment.id)
                        }
                        if let partial = session.livePartial {
                            Text(partial)
                                .font(.system(size: model.settings.fontSize))
                                .italic()
                                .foregroundStyle(.secondary)
                                .id("partial")
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: session.transcript.count) {
                    if let last = session.transcript.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Text("Right-click a line to correct it or to answer a question that was not detected.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func row(_ segment: TranscriptSegment, session: SessionViewModel) -> some View {
        if editingID == segment.id {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Corrected text", text: $editText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
                    .onSubmit { commit(segment.id, session: session) }
                HStack {
                    Button("Save") { commit(segment.id, session: session) }
                    Button("Save & answer") {
                        commit(segment.id, session: session)
                        session.suggest(forSegment: segment.id)
                    }
                    Button("Cancel") { editingID = nil }
                }
                .controlSize(.small)
            }
        } else {
            HStack(alignment: .top, spacing: 6) {
                Text(segment.source.label)
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
                Text(segment.text)
                    .font(.system(size: model.settings.fontSize))
                    .fontWeight(segment.isQuestion ? .semibold : .regular)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button("Correct text…") { editText = segment.text; editingID = segment.id }
                Button("Answer this") { session.suggest(forSegment: segment.id) }
            }
        }
    }

    private func commit(_ id: UUID, session: SessionViewModel) {
        session.updateSegment(id, text: editText)
        editingID = nil
    }
}

struct SuggestionList: View {
    @Environment(AppModel.self) private var model
    var limit: Int? = nil

    var body: some View {
        let session = model.session
        let items = limit.map { Array(session.suggestions.prefix($0)) } ?? session.suggestions
        VStack(alignment: .leading, spacing: 6) {
            if limit == nil {
                Text("Suggestions").font(.headline)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    if items.isEmpty {
                        Text("Suggested answers appear here, newest first.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(items) { suggestion in
                        SuggestionCard(suggestion: suggestion, fontSize: model.settings.fontSize)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// Suggestion cards without their own scroll view (for embedding in an outer ScrollView).
struct SuggestionListContent: View {
    @Environment(AppModel.self) private var model
    var limit: Int

    var body: some View {
        let items = Array(model.session.suggestions.prefix(limit))
        LazyVStack(spacing: 10) {
            if items.isEmpty && model.session.pendingQuestions.isEmpty {
                Text("Suggested answers appear here, newest first.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(items) { suggestion in
                SuggestionCard(suggestion: suggestion, fontSize: model.settings.fontSize)
            }
        }
    }
}
