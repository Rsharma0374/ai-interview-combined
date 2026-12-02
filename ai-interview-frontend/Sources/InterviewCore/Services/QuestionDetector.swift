import Foundation

/// Heuristic question detection and classification for transcript segments.
/// Intentionally simple and deterministic so it is easy to test and reason about.
public enum QuestionDetector {
    static let questionPrefixes: [String] = [
        "what", "why", "how", "when", "where", "which", "who",
        "can you", "could you", "would you", "will you", "have you", "do you", "did you", "are you", "is there",
        "tell me", "describe", "walk me through", "explain", "give me", "talk about", "share",
        "imagine", "suppose", "design", "implement", "write a", "what's", "how's",
    ]

    static let behavioralCues: [String] = [
        "tell me about a time", "describe a time", "describe a situation", "give me an example",
        "a time when", "conflict", "disagree", "failure", "mistake", "proud", "challenge you faced",
        "difficult", "stakeholder", "teammate", "leadership", "deadline", "feedback you received",
    ]

    static let technicalCues: [String] = [
        "algorithm", "complexity", "big o", "data structure", "design a", "system design", "implement",
        "difference between", "scale", "database", "sql", "api", "latency", "concurrency", "thread",
        "cache", "memory", "debug", "architecture", "swift", "python", "java", "kubernetes", "linked list",
        "hash", "tree", "graph", "sort", "microservice", "protocol",
    ]

    /// Returns true when the text looks like an interview question.
    public static func isQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 3 else { return false }
        if trimmed.contains("?") { return true }
        let lower = trimmed.lowercased()
        return questionPrefixes.contains { lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + ",") }
    }

    /// Classifies a question when the wording strongly signals a category; otherwise returns nil.
    public static func strongCategory(for text: String) -> InterviewType? {
        let lower = text.lowercased()
        let behavioralHits = behavioralCues.filter { lower.contains($0) }.count
        let technicalHits = technicalCues.filter { containsWord(lower, $0) }.count
        if behavioralHits > technicalHits { return .behavioral }
        if technicalHits > behavioralHits { return .technical }
        return nil
    }

    /// Category used for the answer format: strong cues win, otherwise the session's interview type.
    public static func category(for text: String, sessionType: InterviewType) -> InterviewType {
        strongCategory(for: text) ?? sessionType
    }

    private static func containsWord(_ haystack: String, _ needle: String) -> Bool {
        guard let range = haystack.range(of: needle) else { return false }
        let before = range.lowerBound == haystack.startIndex ? nil : haystack[haystack.index(before: range.lowerBound)]
        let after = range.upperBound == haystack.endIndex ? nil : haystack[range.upperBound]
        let isBoundary: (Character?) -> Bool = { c in c == nil || !(c!.isLetter || c!.isNumber) }
        // Allow simple plurals ("databases", "trees").
        return isBoundary(before) && (isBoundary(after) || after == "s")
    }
}
