import InterviewCore
import SwiftUI

/// Compact assistant shown in the floating panel.
struct FloatingPanelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var session = model.session
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CaptureIndicator()
                SessionStateBadge(state: session.state)
                Spacer()
                SessionButtons(compact: true)
            }

            HStack(spacing: 4) {
                Text("Text size").font(.caption).foregroundStyle(.secondary)
                Button { model.settings.adjustFont(by: -1) } label: { Image(systemName: "textformat.size.smaller") }
                Button { model.settings.adjustFont(by: 1) } label: { Image(systemName: "textformat.size.larger") }
                Spacer()
                Text("\(model.settings.providerStatusText) · \(session.generationStatusText)")
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)

            MockProviderBanner(compact: true)

            AnswerLengthPicker(compact: true)
                .controlSize(.small)
                .labelsHidden()

            if let error = session.errorMessage {
                ErrorBanner(message: error) { session.errorMessage = nil }
            }

            if let partial = session.livePartial {
                Text(partial)
                    .font(.system(size: model.settings.fontSize))
                    .italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else if let last = session.transcript.last {
                Text(last.text)
                    .font(.system(size: model.settings.fontSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    PendingQuestionsList(compact: true)
                    SuggestionListContent(limit: 3)
                }
            }

            TextField("Type a question…", text: $session.typedQuestion)
                .textFieldStyle(.roundedBorder)
                .onSubmit { session.submitTypedQuestion() }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
        .preferredColorScheme(model.settings.appearance.colorScheme)
    }
}
