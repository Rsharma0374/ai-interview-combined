import Foundation
import Observation

/// Session history. In memory by default; written to disk only after the user opts in.
@MainActor
@Observable
public final class HistoryStore {
    public private(set) var records: [SessionRecord] = []
    public private(set) var persistenceEnabled: Bool
    public var lastError: String?

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let defaults: UserDefaults

    nonisolated public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("AIInterviewAssistant", isDirectory: true).appendingPathComponent("history.json")
    }

    public init(fileURL: URL = HistoryStore.defaultFileURL, defaults: UserDefaults = .standard) {
        self.fileURL = fileURL
        self.defaults = defaults
        persistenceEnabled = defaults.bool(forKey: "historyPersistenceEnabled")
        if persistenceEnabled { load() }
    }

    public func add(_ record: SessionRecord) {
        guard !record.isEmpty else { return }
        records.insert(record, at: 0)
        persistIfEnabled()
    }

    public func delete(id: UUID) {
        records.removeAll { $0.id == id }
        persistIfEnabled()
    }

    /// Removes everything from memory and disk.
    public func deleteAll() {
        records.removeAll()
        removeFile()
    }

    /// Opting out also deletes the saved file; in-memory history remains until the app quits.
    public func setPersistence(_ enabled: Bool) {
        persistenceEnabled = enabled
        defaults.set(enabled, forKey: "historyPersistenceEnabled")
        if enabled { persistIfEnabled() } else { removeFile() }
    }

    public var storageLocationDescription: String { fileURL.path }

    // MARK: Export

    public static func markdown(for record: SessionRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        var out = "# \(record.kind == .live ? "Interview session" : "Practice session") — \(formatter.string(from: record.startedAt))\n\n"
        out += "- Interview type: \(record.interviewType.displayName)\n"
        out += "- Ended: \(formatter.string(from: record.endedAt))\n\n"
        if !record.transcript.isEmpty {
            out += "## Transcript\n\n"
            for segment in record.transcript {
                out += "- **\(segment.source.label)\(segment.isQuestion ? " · question" : ""):** \(segment.text)\n"
            }
            out += "\n"
        }
        if !record.suggestions.isEmpty {
            out += "## Suggestions\n\n"
            for suggestion in record.suggestions.reversed() {
                out += "### \(suggestion.question)\n\n_\(suggestion.category.displayName)_\n\n\(suggestion.text)\n\n"
            }
        }
        if !record.practiceTurns.isEmpty {
            out += "## Practice\n\n"
            for (index, turn) in record.practiceTurns.enumerated() {
                out += "### Q\(index + 1): \(turn.question)\n\n**Your answer:** \(turn.answer)\n\n\(turn.feedback)\n\n"
            }
        }
        return out
    }

    // MARK: Disk

    private func persistIfEnabled() {
        guard persistenceEnabled else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(records).write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            lastError = "Could not save history: \(error.localizedDescription)"
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            records = try decoder.decode([SessionRecord].self, from: data)
        } catch {
            lastError = "Saved history could not be read and was ignored."
        }
    }

    private func removeFile() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do { try FileManager.default.removeItem(at: fileURL) }
            catch { lastError = "Could not delete saved history: \(error.localizedDescription)" }
        }
    }
}
