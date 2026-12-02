import Foundation

// MARK: - Request model

public struct AIMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var content: String

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

/// What a request is for. Real providers only use `system`/`messages`;
/// the mock service uses this metadata to produce deterministic, offline output.
public enum AIRequestKind: Equatable, Sendable {
    case answerSuggestion(category: InterviewType)
    case practiceQuestion(type: InterviewType, previousQuestions: [String])
    case practiceFeedback(type: InterviewType)
}

public struct AIRequestMetadata: Equatable, Sendable {
    public var kind: AIRequestKind
    public var question: String
    public var answer: String
    public var context: InterviewContext
    public var style: AnswerStyle

    public init(kind: AIRequestKind, question: String = "", answer: String = "", context: InterviewContext, style: AnswerStyle = .default) {
        self.kind = kind
        self.question = question
        self.answer = answer
        self.context = context
        self.style = style
    }
}

/// An image attached to the final user message. Only sent when the user consented and the
/// selected model accepts image input; never written to disk.
public struct AIImage: Equatable, Sendable {
    public var data: Data
    public var mediaType: String

    public init(data: Data, mediaType: String = "image/jpeg") {
        self.data = data
        self.mediaType = mediaType
    }
}

public struct AIRequest: Equatable, Sendable {
    public var system: String
    public var messages: [AIMessage]
    public var maxTokens: Int
    public var metadata: AIRequestMetadata
    public var images: [AIImage]

    public init(system: String, messages: [AIMessage], maxTokens: Int, metadata: AIRequestMetadata, images: [AIImage] = []) {
        self.system = system
        self.messages = messages
        self.maxTokens = maxTokens
        self.metadata = metadata
        self.images = images
    }
}

// MARK: - Errors

public enum AIServiceError: LocalizedError, Equatable {
    case missingAPIKey
    case consentRequired(provider: String)
    case invalidCredentials(provider: String)
    case insufficientCredit(provider: String, message: String)
    case modelUnavailable(model: String, message: String)
    case permissionDenied(message: String)
    case rateLimited(message: String)
    case imagesNotSupported(model: String)
    case http(status: Int, message: String)
    case refusal(category: String?)
    case invalidResponse
    case network(String)
    case streamInterrupted

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No API key found. Add one in Settings › AI Provider (stored in the macOS Keychain)."
        case .consentRequired(let provider):
            return "Review the data-sharing disclosure for \(provider) in Settings before sending content to it."
        case .invalidCredentials(let provider):
            return "\(provider) rejected the API key. Check or replace it in Settings › AI Provider."
        case .insufficientCredit(let provider, let message):
            return "Your \(provider) account has insufficient credit or quota. Add billing or credit with the provider. \(message)"
        case .modelUnavailable(let model, let message):
            return "The model “\(model)” is not available to this key. Choose another model in Settings. \(message)"
        case .permissionDenied(let message):
            return "This key is not allowed to perform the request (403). \(message)"
        case .rateLimited(let message):
            return "Rate limited by the provider. Wait a moment and retry. \(message)"
        case .imagesNotSupported(let model):
            return "“\(model)” does not accept image input. The extracted text is sent instead."
        case .http(let status, let message):
            switch status {
            case 401: return "The provider rejected the API key (401). Check the key in Settings."
            case 429: return "Rate limited by the provider (429). Try again shortly. \(message)"
            case 500...599: return "The provider is unavailable (\(status)). Try again shortly. \(message)"
            default: return "Provider error \(status): \(message)"
            }
        case .refusal(let category):
            if let category { return "The model declined this request (category: \(category))." }
            return "The model declined this request."
        case .invalidResponse:
            return "The provider returned a response the app could not read."
        case .network(let message):
            return "Network error: \(message)"
        case .streamInterrupted:
            return "The response stream ended unexpectedly. The partial answer is shown; try again for a full one."
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .http(let status, _): return status == 408 || status == 429 || status >= 500
        case .rateLimited, .network, .streamInterrupted: return true
        default: return false
        }
    }
}

// MARK: - Service protocol

/// A streaming text generator. Implementations must honour task cancellation promptly.
public protocol AIResponseService: Sendable {
    var displayName: String { get }
    /// True when requests leave the device. Used to gate the data-sharing disclosure.
    var sendsDataExternally: Bool { get }
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error>
}

/// Wraps an async producer into an AsyncThrowingStream whose termination cancels the producer.
func makeCancellableStream(
    _ body: @escaping @Sendable (AsyncThrowingStream<String, Error>.Continuation) async throws -> Void
) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try await body(continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

// MARK: - Provider configuration

public enum AIProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case mock
    case anthropic
    case openAI = "openai"
    case deepSeek = "deepseek"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mock: return "Mock (offline, no API key)"
        case .anthropic: return "Anthropic Claude"
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        }
    }

    public var shortName: String {
        switch self {
        case .mock: return "Mock"
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        }
    }

    public var sendsDataExternally: Bool { self != .mock }
    public var requiresAPIKey: Bool { self != .mock }

    /// Keychain account holding this provider's key.
    public var keychainAccount: String { "\(rawValue)-api-key" }

    public var defaultBaseURL: URL {
        switch self {
        case .mock, .anthropic: return URL(string: "https://api.anthropic.com")!
        case .openAI: return URL(string: "https://api.openai.com")!
        case .deepSeek: return URL(string: "https://api.deepseek.com")!
        }
    }

    public var defaultModel: String {
        switch self {
        case .mock: return "mock"
        case .anthropic: return "claude-opus-5-5"
        case .openAI: return "gpt-5-mini"
        case .deepSeek: return "deepseek-flash"
        }
    }

    /// Suggestions shown before a key is verified; the verified model list replaces these.
    public var suggestedModels: [String] {
        switch self {
        case .mock: return ["mock"]
        case .anthropic: return ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-1"]
        case .openAI: return ["gpt-5-mini", "gpt-5", "gpt-4.1-mini", "gpt-4o-mini"]
        case .deepSeek: return ["deepseek-flash", "deepseek-v4-pro"]
        }
    }

    /// Accepts base URLs copied from docs or Postman (".../v1", trailing "/") and returns the host root
    /// the adapters expect; they append the versioned path themselves.
    public static func normalizedBaseURL(_ url: URL) -> URL {
        var string = url.absoluteString
        while string.hasSuffix("/") { string.removeLast() }
        if string.hasSuffix("/v1") { string.removeLast(3) }
        while string.hasSuffix("/") { string.removeLast() }
        return URL(string: string) ?? url
    }

    /// Whether a model accepts image input, per each provider's documentation.
    /// OpenAI support is inferred from model families; unknown models are treated as text-only.
    public func supportsImageInput(model: String) -> Bool {
        let m = model.lowercased()
        switch self {
        case .mock: return true
        case .anthropic: return m.hasPrefix("claude-")
        case .openAI:
            if m.contains("audio") || m.contains("realtime") || m.contains("search") || m.contains("transcribe") || m.contains("tts") { return false }
            return ["gpt-4o", "gpt-4.1", "gpt-5", "o1", "o3", "o4"].contains { m.hasPrefix($0) } && !m.hasPrefix("o1-mini") && !m.hasPrefix("o3-mini")
        case .deepSeek: return false
        }
    }
}

/// Maps provider HTTP errors to user-actionable errors. Each provider reports billing and
/// access problems differently, so the mapping is provider-specific.
public enum ProviderErrorClassifier {
    public static func classify(provider: AIProviderKind, model: String, status: Int, body: String) -> AIServiceError {
        let parsed = parse(body)
        let message = parsed.message ?? String(body.prefix(300))
        let lower = (message + " " + (parsed.code ?? "") + " " + (parsed.type ?? "")).lowercased()

        switch status {
        case 401:
            return .invalidCredentials(provider: provider.shortName)
        case 402:
            return .insufficientCredit(provider: provider.shortName, message: message)
        case 403:
            if lower.contains("model") { return .modelUnavailable(model: model, message: message) }
            return .permissionDenied(message: message)
        case 404:
            if lower.contains("model") || parsed.type == "not_found_error" || parsed.code == "model_not_found" {
                return .modelUnavailable(model: model, message: message)
            }
            return .http(status: status, message: message)
        case 429:
            if parsed.code == "insufficient_quota" || lower.contains("quota") || lower.contains("billing") {
                return .insufficientCredit(provider: provider.shortName, message: message)
            }
            return .rateLimited(message: message)
        case 400:
            if lower.contains("credit balance") || lower.contains("insufficient") && lower.contains("balance") {
                return .insufficientCredit(provider: provider.shortName, message: message)
            }
            if lower.contains("model") && (lower.contains("not found") || lower.contains("does not exist") || lower.contains("invalid model")) {
                return .modelUnavailable(model: model, message: message)
            }
            return .http(status: status, message: message)
        default:
            return .http(status: status, message: message)
        }
    }

    struct Parsed { var message: String?; var code: String?; var type: String? }

    static func parse(_ body: String) -> Parsed {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Parsed() }
        if let error = json["error"] as? [String: Any] {
            return Parsed(message: error["message"] as? String,
                          code: (error["code"] as? String) ?? (error["code"] as? Int).map(String.init),
                          type: error["type"] as? String)
        }
        return Parsed(message: json["message"] as? String)
    }
}

/// Reads a non-200 response body (bounded) for error classification.
func readErrorBody(_ bytes: URLSession.AsyncBytes) async -> String {
    var body = ""
    do {
        for try await line in bytes.lines {
            body += line
            if body.count > 4_000 { break }
        }
    } catch {}
    return body
}
