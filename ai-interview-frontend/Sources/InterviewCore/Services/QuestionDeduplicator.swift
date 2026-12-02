import Foundation

/// Suppresses repeated answers for the same question arriving from partial transcripts,
/// repeated recognition results, repeated screen captures, or audio and screen at once.
public struct QuestionDeduplicator: Sendable {
    /// How long a question blocks near-duplicates.
    public var window: TimeInterval
    /// Word-set similarity (Jaccard) at or above which two questions count as the same.
    public var similarityThreshold: Double

    private var recent: [(normalized: String, words: Set<String>, at: Date)] = []

    public init(window: TimeInterval = 120, similarityThreshold: Double = 0.8) {
        self.window = window
        self.similarityThreshold = similarityThreshold
    }

    public static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func similarity(_ a: String, _ b: String) -> Double {
        let wa = Set(normalize(a).split(separator: " ").map(String.init))
        let wb = Set(normalize(b).split(separator: " ").map(String.init))
        return similarity(wa, wb)
    }

    static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    public func isDuplicate(_ text: String, now: Date = Date()) -> Bool {
        let normalized = Self.normalize(text)
        guard !normalized.isEmpty else { return true }
        let words = Set(normalized.split(separator: " ").map(String.init))
        return recent.contains { entry in
            guard now.timeIntervalSince(entry.at) <= window else { return false }
            if entry.normalized == normalized { return true }
            // A partial transcript that is a prefix/substring of an already-seen question (or vice versa).
            if entry.normalized.contains(normalized) || normalized.contains(entry.normalized) {
                return min(entry.words.count, words.count) >= 3
            }
            return Self.similarity(entry.words, words) >= similarityThreshold
        }
    }

    /// Records the question and returns true if it was new.
    @discardableResult
    public mutating func register(_ text: String, now: Date = Date()) -> Bool {
        prune(now: now)
        guard !isDuplicate(text, now: now) else { return false }
        let normalized = Self.normalize(text)
        recent.append((normalized, Set(normalized.split(separator: " ").map(String.init)), now))
        return true
    }

    public mutating func reset() { recent.removeAll() }

    private mutating func prune(now: Date) {
        recent.removeAll { now.timeIntervalSince($0.at) > window }
    }
}
