import Foundation

public struct AnthropicConfiguration: Equatable, Sendable {
    public static let defaultBaseURL = URL(string: "https://api.anthropic.com")!
    public static let defaultModel = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"
    /// Beta header for the `fallbacks: "default"` form of server-side refusal fallbacks.
    public static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let fallbackCapableModels: Set<String> = ["claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    public var baseURL: URL
    public var model: String
    /// `low` | `medium` | `high` | `xhigh` | `max`. Lower effort answers faster.
    public var effort: String
    public var apiKey: String

    public init(baseURL: URL = AnthropicConfiguration.defaultBaseURL, model: String = AnthropicConfiguration.defaultModel, effort: String = "low", apiKey: String) {
        self.baseURL = baseURL
        self.model = model
        self.effort = effort
        self.apiKey = apiKey
    }

    var usesServerFallbacks: Bool {
        baseURL.host == "api.anthropic.com" && Self.fallbackCapableModels.contains(model)
    }

    var supportsEffort: Bool { !model.hasPrefix("claude-haiku-4") }
}

/// Parses Anthropic Messages API server-sent events, one `data:` line at a time.
public enum AnthropicSSEEvent: Equatable {
    case textDelta(String)
    case stop(reason: String?, refusalCategory: String?)
    case messageStop
    case error(type: String, message: String)
    case ignored
}

public enum AnthropicSSEParser {
    public static func parse(line: String) -> AnthropicSSEEvent {
        guard line.hasPrefix("data:") else { return .ignored }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return .ignored }

        switch type {
        case "content_block_delta":
            if let delta = json["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                return .textDelta(text)
            }
            return .ignored
        case "message_delta":
            let delta = json["delta"] as? [String: Any]
            let reason = delta?["stop_reason"] as? String
            let details = delta?["stop_details"] as? [String: Any]
            return .stop(reason: reason, refusalCategory: details?["category"] as? String)
        case "message_stop":
            return .messageStop
        case "error":
            let error = json["error"] as? [String: Any]
            return .error(type: error?["type"] as? String ?? "error", message: error?["message"] as? String ?? "Unknown error")
        default:
            return .ignored
        }
    }

    static func errorMessage(fromBody body: String) -> String {
        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return String(body.prefix(300))
    }
}

/// Streams answers from the Anthropic Messages API over raw HTTPS + SSE (there is no official Swift SDK).
/// The API key is passed in from the Keychain at call time and is never logged.
public struct AnthropicService: AIResponseService {
    public let configuration: AnthropicConfiguration
    private let session: URLSession
    private let maxRetries: Int

    public var displayName: String { "Anthropic (\(configuration.model))" }
    public var sendsDataExternally: Bool { true }

    public init(configuration: AnthropicConfiguration, session: URLSession = .shared, maxRetries: Int = 2) {
        self.configuration = configuration
        self.session = session
        self.maxRetries = maxRetries
    }

    func makeURLRequest(for request: AIRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/messages"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.setValue(configuration.apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(AnthropicConfiguration.apiVersion, forHTTPHeaderField: "anthropic-version")

        var body: [String: Any] = [
            "model": configuration.model,
            "max_tokens": request.maxTokens,
            "stream": true,
            "system": request.system,
            "messages": Self.messagesJSON(for: request),
        ]
        if configuration.supportsEffort {
            body["output_config"] = ["effort": configuration.effort]
        }
        if configuration.usesServerFallbacks {
            body["fallbacks"] = "default"
            urlRequest.setValue(AnthropicConfiguration.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    /// Images are attached to the last user message as base64 `image` blocks, before its text.
    static func messagesJSON(for request: AIRequest) -> [[String: Any]] {
        let lastUserIndex = request.messages.lastIndex { $0.role == .user }
        return request.messages.enumerated().map { index, message in
            guard index == lastUserIndex, !request.images.isEmpty else {
                return ["role": message.role.rawValue, "content": message.content]
            }
            var blocks: [[String: Any]] = request.images.map {
                ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
            }
            blocks.append(["type": "text", "text": message.content])
            return ["role": message.role.rawValue, "content": blocks]
        }
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        let configuration = self.configuration
        let session = self.session
        let maxRetries = self.maxRetries
        let urlRequest: URLRequest
        do {
            guard !configuration.apiKey.isEmpty else { throw AIServiceError.missingAPIKey }
            if !request.images.isEmpty && !AIProviderKind.anthropic.supportsImageInput(model: configuration.model) {
                throw AIServiceError.imagesNotSupported(model: configuration.model)
            }
            urlRequest = try makeURLRequest(for: request)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }

        return makeCancellableStream { continuation in
            var attempt = 0
            while true {
                var producedOutput = false
                do {
                    try await Self.run(urlRequest, session: session, model: configuration.model) { text in
                        producedOutput = true
                        continuation.yield(text)
                    }
                    return
                } catch let error as AIServiceError where error.isRetryable && !producedOutput && attempt < maxRetries {
                    // Retry only before any text reached the UI, so answers are never duplicated.
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                }
            }
        }
    }

    private static func run(_ urlRequest: URLRequest, session: URLSession, model: String, onText: (String) -> Void) async throws {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: urlRequest)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw AIServiceError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw AIServiceError.invalidResponse }
        guard http.statusCode == 200 else {
            let body = await readErrorBody(bytes)
            throw ProviderErrorClassifier.classify(provider: .anthropic, model: model, status: http.statusCode, body: body)
        }

        var sawMessageStop = false
        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                switch AnthropicSSEParser.parse(line: line) {
                case .textDelta(let text):
                    onText(text)
                case .stop(let reason, let category):
                    if reason == "refusal" { throw AIServiceError.refusal(category: category) }
                    if reason == "max_tokens" { onText("\n\n_[Answer truncated at the length limit.]_") }
                case .messageStop:
                    sawMessageStop = true
                case .error(let type, let message):
                    if type == "rate_limit_error" { throw AIServiceError.rateLimited(message: message) }
                    throw AIServiceError.http(status: type == "overloaded_error" ? 529 : 500, message: message)
                case .ignored:
                    break
                }
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw AIServiceError.network(error.localizedDescription)
        }
        if Task.isCancelled { throw CancellationError() }
        guard sawMessageStop else { throw AIServiceError.streamInterrupted }
    }
}
