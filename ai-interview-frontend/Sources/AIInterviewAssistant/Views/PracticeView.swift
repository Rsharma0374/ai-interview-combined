import InterviewCore
import SwiftUI

struct PracticeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var practice = model.practice
        let fontSize = model.settings.fontSize
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("The AI asks a \(model.session.context.type.displayName.lowercased()) question based on your job description, waits for your answer, then scores clarity, relevance and completeness. Change the interview type in Setup.")
                    .foregroundStyle(.secondary)

                MockProviderBanner()

                if let error = practice.errorMessage {
                    ErrorBanner(message: error) { practice.errorMessage = nil }
                }

                HStack {
                    Button(practice.turns.isEmpty && practice.phase == .idle ? "Start practice" : "Next question") {
                        practice.askNextQuestion()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(practice.isBusy)

                    if practice.isBusy {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { practice.cancelStreaming() }
                    }
                    Spacer()
                    Button("End practice", role: .destructive) { practice.endPractice() }
                        .disabled(practice.turns.isEmpty && practice.phase == .idle)
                }

                if !practice.currentQuestion.isEmpty {
                    GroupBox("Interviewer") {
                        Text(practice.currentQuestion)
                            .font(.system(size: fontSize + 2, weight: .semibold))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                }

                if practice.phase == .awaitingAnswer || practice.phase == .evaluating || practice.phase == .reviewed {
                    GroupBox("Your answer") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextEditor(text: $practice.answerDraft)
                                .font(.system(size: fontSize))
                                .frame(minHeight: 140)
                                .disabled(practice.phase != .awaitingAnswer)
                            if let partial = practice.dictationPartial {
                                Text(partial).italic().foregroundStyle(.secondary)
                            }
                            HStack {
                                Button {
                                    practice.toggleDictation()
                                } label: {
                                    Label(practice.isDictating ? "Stop dictation" : "Dictate with microphone",
                                          systemImage: practice.isDictating ? "mic.fill" : "mic")
                                }
                                .disabled(practice.phase != .awaitingAnswer)
                                if practice.isDictating { CaptureIndicator() }
                                Spacer()
                                Button("Submit answer") { practice.submitAnswer() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(practice.phase != .awaitingAnswer || practice.answerDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding(4)
                    }
                }

                if !practice.feedback.isEmpty {
                    GroupBox("Feedback") {
                        MarkdownText(text: practice.feedback)
                            .font(.system(size: fontSize))
                            .padding(4)
                    }
                }

                if !practice.turns.isEmpty {
                    Text("This practice session").font(.headline)
                    ForEach(Array(practice.turns.enumerated()), id: \.element.id) { index, turn in
                        DisclosureGroup("Q\(index + 1): \(turn.question)") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Your answer").font(.caption.bold())
                                Text(turn.answer).textSelection(.enabled)
                                Divider()
                                MarkdownText(text: turn.feedback)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Practice Mode")
    }
}
