import AppKit
import InterviewCore
import SwiftUI
import UniformTypeIdentifiers

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedID: UUID?
    @State private var confirmDeleteAll = false
    @State private var confirmEnablePersistence = false

    var body: some View {
        let history = model.history
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Save session history to disk", isOn: Binding(
                        get: { history.persistenceEnabled },
                        set: { enabled in
                            if enabled { confirmEnablePersistence = true } else { history.setPersistence(false) }
                        }
                    ))
                    Text(history.persistenceEnabled
                         ? "History is saved as a JSON file at \(history.storageLocationDescription), protected by your macOS account (and FileVault, if enabled). Turning this off deletes that file."
                         : "History is kept in memory only and disappears when you quit. Nothing is written to disk unless you turn this on or export a session.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }

            if let error = history.lastError {
                ErrorBanner(message: error) { history.lastError = nil }
            }

            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if history.records.isEmpty {
                            Text("Finished sessions appear here.").foregroundStyle(.secondary).padding(8)
                        }
                        ForEach(history.records) { record in
                            Button { selectedID = record.id } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.kind == .live ? "Live session" : "Practice").bold()
                                    Text(record.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                    Text("\(record.interviewType.displayName) · \(summary(record))").font(.caption2).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(selectedID == record.id ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4)
                }
                .frame(width: 250)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))

                Group {
                    if let record = history.records.first(where: { $0.id == selectedID }) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button("Export as Markdown…") { export(record) }
                                Spacer()
                                Button("Delete", role: .destructive) {
                                    history.delete(id: record.id)
                                    selectedID = nil
                                }
                            }
                            ScrollView {
                                MarkdownText(text: HistoryStore.markdown(for: record))
                                    .font(.system(size: model.settings.fontSize))
                                    .padding(4)
                            }
                        }
                    } else {
                        Text("Select a session to view, export or delete it.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Spacer()
                Button("Delete all history", role: .destructive) { confirmDeleteAll = true }
                    .disabled(history.records.isEmpty && !history.persistenceEnabled)
            }
        }
        .padding()
        .navigationTitle("History")
        .confirmationDialog("Delete all session history?", isPresented: $confirmDeleteAll) {
            Button("Delete all", role: .destructive) { history.deleteAll(); selectedID = nil }
        } message: {
            Text("This removes every session from memory and deletes the saved history file, if any. Exported files are not affected.")
        }
        .confirmationDialog("Save history to disk?", isPresented: $confirmEnablePersistence) {
            Button("Save history") { history.setPersistence(true) }
        } message: {
            Text("Transcripts, suggestions and practice answers will be stored in your Application Support folder until you delete them or turn this off.")
        }
    }

    private func summary(_ record: SessionRecord) -> String {
        record.kind == .live
            ? "\(record.suggestions.count) suggestions"
            : "\(record.practiceTurns.count) questions"
    }

    private func export(_ record: SessionRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "interview-\(record.startedAt.formatted(.iso8601.year().month().day())).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try HistoryStore.markdown(for: record).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.history.lastError = "Export failed: \(error.localizedDescription)"
        }
    }
}
