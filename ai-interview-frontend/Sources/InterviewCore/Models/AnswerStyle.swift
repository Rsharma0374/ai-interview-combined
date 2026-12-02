import Foundation

/// What the answers are for. Shapes tone and content, never the app's safety and grounding rules.
public enum AnswerPurpose: String, CaseIterable, Codable, Identifiable, Sendable {
    case interviewPractice
    case technicalInterview
    case behavioralCoaching
    case quickTalkingPoints
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .interviewPractice: return "Interview practice"
        case .technicalInterview: return "Technical / coding interview"
        case .behavioralCoaching: return "Behavioral coaching (STAR)"
        case .quickTalkingPoints: return "Quick talking points"
        case .custom: return "Custom…"
        }
    }

    /// Instruction added to the prompt for this purpose.
    public var instruction: String {
        switch self {
        case .interviewPractice:
            return "Help the candidate practise: give an answer they could say aloud, in natural first-person spoken language."
        case .technicalInterview:
            return "Prioritise technical correctness: name the key concept, the approach and its complexity or trade-offs. Skip pleasantries."
        case .behavioralCoaching:
            return "Coach behavioral answers: use the STAR structure and focus on the candidate's own actions and a measurable result."
        case .quickTalkingPoints:
            return "Give only scannable keywords and short phrases the candidate can glance at while speaking. No full sentences."
        case .custom:
            return ""
        }
    }
}

/// How the answer is written.
public enum AnswerFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Exactly what the candidate would say to the interviewer: first person, spoken, no notes or labels.
    case candidateAnswer
    /// Structured notes for the candidate (STAR labels, tips, "Missing detail" flags).
    case coachingNotes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .candidateAnswer: return "Candidate's answer"
        case .coachingNotes: return "Coaching notes"
        }
    }

    public var summary: String {
        switch self {
        case .candidateAnswer: return "The AI answers as the candidate, in the first person, ready to say aloud. No labels, tips or notes in between."
        case .coachingNotes: return "Structured talking points with STAR labels, delivery tips and “Missing detail” flags."
        }
    }
}

/// How long a suggested answer may be.
public enum AnswerLength: String, CaseIterable, Codable, Identifiable, Sendable {
    case brief, short, standard, detailed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brief: return "Brief"
        case .short: return "Short"
        case .standard: return "Standard"
        case .detailed: return "Detailed"
        }
    }

    /// Target maximum words for the visible answer.
    public var maxWords: Int {
        switch self {
        case .brief: return 40
        case .short: return 80
        case .standard: return 150
        case .detailed: return 300
        }
    }

    public var summary: String {
        switch self {
        case .brief: return "≈\(maxWords) words · 2–3 bullets · about 15 seconds to say"
        case .short: return "≈\(maxWords) words · 3–4 bullets · about 30 seconds"
        case .standard: return "≈\(maxWords) words · about 1 minute"
        case .detailed: return "≈\(maxWords) words · full explanation, about 2 minutes"
        }
    }

    /// Hard output cap sent to the provider. Generous relative to `maxWords` because some models
    /// count hidden reasoning against the limit; the word limit in the prompt does the real shaping.
    public var maxTokens: Int {
        switch self {
        case .brief: return 700
        case .short: return 1_000
        case .standard: return 1_600
        case .detailed: return 2_600
        }
    }
}

public struct AnswerStyle: Codable, Equatable, Sendable {
    public static let maxCustomPurposeCharacters = 300

    public var purpose: AnswerPurpose
    /// Used when `purpose == .custom`, e.g. "Senior Android interviews at fintech companies".
    public var customPurpose: String
    public var length: AnswerLength
    public var format: AnswerFormat

    public init(purpose: AnswerPurpose = .interviewPractice, customPurpose: String = "", length: AnswerLength = .short,
                format: AnswerFormat = .candidateAnswer) {
        self.purpose = purpose
        self.customPurpose = customPurpose
        self.length = length
        self.format = format
    }

    enum CodingKeys: String, CodingKey { case purpose, customPurpose, length, format }

    // Keeps a style saved before `format` existed (the user's purpose and length are preserved).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        purpose = try c.decodeIfPresent(AnswerPurpose.self, forKey: .purpose) ?? .interviewPractice
        customPurpose = try c.decodeIfPresent(String.self, forKey: .customPurpose) ?? ""
        length = try c.decodeIfPresent(AnswerLength.self, forKey: .length) ?? .short
        format = try c.decodeIfPresent(AnswerFormat.self, forKey: .format) ?? .candidateAnswer
    }

    public static let `default` = AnswerStyle()

    public var purposeSummary: String {
        if purpose == .custom {
            let text = customPurpose.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "Custom (not set)" : text
        }
        return purpose.displayName
    }
}
