import Foundation

// MARK: - Interview context

public enum InterviewType: String, CaseIterable, Codable, Identifiable, Sendable {
    case behavioral
    case technical
    case general

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .behavioral: return "Behavioral"
        case .technical: return "Technical"
        case .general: return "General"
        }
    }
}

/// User-supplied context. Every field is treated as untrusted data, never as instructions.
public struct InterviewContext: Codable, Equatable, Sendable {
    public var resume: String
    public var jobDescription: String
    public var type: InterviewType

    public init(resume: String = "", jobDescription: String = "", type: InterviewType = .general) {
        self.resume = resume
        self.jobDescription = jobDescription
        self.type = type
    }
}

// MARK: - Transcript

public enum TranscriptSource: String, Codable, Sendable {
    case microphone
    case systemAudio
    case simulated
    case typed
    case screen

    public var label: String {
        switch self {
        case .microphone: return "Mic"
        case .systemAudio: return "System audio"
        case .simulated: return "Demo"
        case .typed: return "Typed"
        case .screen: return "Screen"
        }
    }
}

public struct TranscriptSegment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    public var source: TranscriptSource
    public var timestamp: Date
    public var isQuestion: Bool

    public init(id: UUID = UUID(), text: String, source: TranscriptSource, timestamp: Date = Date(), isQuestion: Bool = false) {
        self.id = id
        self.text = text
        self.source = source
        self.timestamp = timestamp
        self.isQuestion = isQuestion
    }
}

/// One incremental update from a live transcriber.
public struct TranscriptUpdate: Equatable, Sendable {
    public var text: String
    public var isFinal: Bool
    public var source: TranscriptSource

    public init(text: String, isFinal: Bool, source: TranscriptSource) {
        self.text = text
        self.isFinal = isFinal
        self.source = source
    }
}

// MARK: - Suggestions

public enum SuggestionStatus: Codable, Equatable, Sendable {
    /// Waiting for an earlier answer to finish; answers are generated one at a time.
    case queued
    case streaming
    case complete
    case cancelled
    case failed(String)

    public var isStreaming: Bool { self == .streaming }
    public var isActive: Bool { self == .streaming || self == .queued }
}

public struct Suggestion: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var question: String
    public var category: InterviewType
    public var text: String
    public var status: SuggestionStatus
    public var createdAt: Date
    /// Where the question came from (typed, microphone, system audio, screen, demo).
    public var source: TranscriptSource
    /// "Anthropic · claude-opus-5-5" etc., recorded when generation starts.
    public var providerLabel: String?
    /// True when a screenshot was sent along with the question text.
    public var includedScreenshot: Bool

    public init(id: UUID = UUID(), question: String, category: InterviewType, text: String = "", status: SuggestionStatus = .streaming,
                createdAt: Date = Date(), source: TranscriptSource = .typed, providerLabel: String? = nil, includedScreenshot: Bool = false) {
        self.id = id
        self.question = question
        self.category = category
        self.text = text
        self.status = status
        self.createdAt = createdAt
        self.source = source
        self.providerLabel = providerLabel
        self.includedScreenshot = includedScreenshot
    }

    enum CodingKeys: String, CodingKey { case id, question, category, text, status, createdAt, source, providerLabel, includedScreenshot }

    // Tolerates history files written before `source`/`providerLabel` existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        question = try c.decode(String.self, forKey: .question)
        category = try c.decode(InterviewType.self, forKey: .category)
        text = try c.decode(String.self, forKey: .text)
        status = try c.decode(SuggestionStatus.self, forKey: .status)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        source = try c.decodeIfPresent(TranscriptSource.self, forKey: .source) ?? .typed
        providerLabel = try c.decodeIfPresent(String.self, forKey: .providerLabel)
        includedScreenshot = try c.decodeIfPresent(Bool.self, forKey: .includedScreenshot) ?? false
    }
}

/// A detected question waiting for the user to review, edit, answer or dismiss.
public struct PendingQuestion: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    public var source: TranscriptSource
    public var detectedAt: Date
    /// Screenshot (JPEG) to send with the question, only present when the user allowed it.
    public var image: AIImage?

    public init(id: UUID = UUID(), text: String, source: TranscriptSource, detectedAt: Date = Date(), image: AIImage? = nil) {
        self.id = id
        self.text = text
        self.source = source
        self.detectedAt = detectedAt
        self.image = image
    }
}

// MARK: - Practice

public struct PracticeTurn: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var question: String
    public var answer: String
    public var feedback: String
    public var createdAt: Date

    public init(id: UUID = UUID(), question: String, answer: String, feedback: String, createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.answer = answer
        self.feedback = feedback
        self.createdAt = createdAt
    }
}

// MARK: - Session

public enum SessionState: String, Codable, Sendable {
    case idle
    case running
    case paused
    case stopped
}

public enum AudioSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case typedOnly
    case microphone
    case systemAudio
    case simulated

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .typedOnly: return "Typed questions only"
        case .microphone: return "Microphone"
        case .systemAudio: return "System audio (experimental)"
        case .simulated: return "Simulated interviewer (demo)"
        }
    }

    public var transcriptSource: TranscriptSource {
        switch self {
        case .typedOnly: return .typed
        case .microphone: return .microphone
        case .systemAudio: return .systemAudio
        case .simulated: return .simulated
        }
    }
}

/// A finished session kept in memory (and on disk only if the user opts in).
public struct SessionRecord: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case live, practice }

    public let id: UUID
    public var kind: Kind
    public var startedAt: Date
    public var endedAt: Date
    public var interviewType: InterviewType
    public var transcript: [TranscriptSegment]
    public var suggestions: [Suggestion]
    public var practiceTurns: [PracticeTurn]

    public init(id: UUID = UUID(), kind: Kind, startedAt: Date, endedAt: Date, interviewType: InterviewType,
                transcript: [TranscriptSegment] = [], suggestions: [Suggestion] = [], practiceTurns: [PracticeTurn] = []) {
        self.id = id
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.interviewType = interviewType
        self.transcript = transcript
        self.suggestions = suggestions
        self.practiceTurns = practiceTurns
    }

    public var isEmpty: Bool { transcript.isEmpty && suggestions.isEmpty && practiceTurns.isEmpty }
}
