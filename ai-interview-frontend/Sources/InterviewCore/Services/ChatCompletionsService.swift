import Foundation

/// Parses Chat Completions-style server-sent events (OpenAI and DeepSeek).
public enum ChatCompletionsSSEEvent: Equatable {
    case textDelta(String)
    case finish(reason: String)
    case done
    case error(message: String, code: String?)
    case ignored
}

public enum ChatCompletionsSSEParser {
    public static func parse(line: String) -> ChatCompletionsSSEEvent {
        guard line.hasPrefix("data:") else { return .ignored } // includes ": keep-alive" comments
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .ignored }

        if let error = json["error"] as? [String: Any] {
            return .error(message: error["message"] as? String ?? "Unknown error", code: error["code"] as? String)
        }
        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return .ignored }
        // DeepSeek reasoning models stream `reasoning_content` separately; only `content` is the answer.
        if let delta = choice["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty {
            return .textDelta(text)
        }
        if let reason = choice["finish_reason"] as? String { return .finish(reason: reason) }
        return .ignored
    }
}

/// Streaming client for OpenAI's Chat Completions API (`POST /v1/chat/completions`) and
/// DeepSeek's OpenAI-format API (`POST /chat/completions`). The two differ in path,
/// token-limit parameter, image support and billing errors, which are handled per provider.
public struct ChatCompletionsService: AIResponseService {
    public struct Configuration: Equatable, Sendable {
        public var provider: AIProviderKind
        public var baseURL: URL
        public var model: String
        public var apiKey: String

        public init(provider: AIProviderKind, baseURL: URL? = nil, model: String, apiKey: String) {
            precondition(provider == .openAI || provider == .deepSeek, "ChatCompletionsService supports OpenAI and DeepSeek only")
            self.provider = provider
            self.baseURL = baseURL ?? provider.defaultBaseURL
            self.model = model
            self.apiKey = apiKey
        }

        var endpoint: URL {
            provider == .openAI
                ? baseURL.appendingPathComponent("v1/chat/completions")
                : baseURL.appendingPathComponent("chat/completions")
        }
    }

    public let configuration: Configuration
    private let session: URLSession
    private let maxRetries: Int

    public var displayName: String { "\(configuration.provider.shortName) (\(configuration.model))" }
    public var sendsDataExternally: Bool { true }

    public init(configuration: Configuration, session: URLSession = .shared, maxRetries: Int = 2) {
        self.configuration = configuration
        self.session = session
        self.maxRetries = maxRetries
    }

    func makeURLRequest(for request: AIRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: configuration.endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "authorization")

        var messages: [[String: Any]] = [["role": "system", "content": request.system]]
        let lastUserIndex = request.messages.lastIndex { $0.role == .user }
        for (index, message) in request.messages.enumerated() {
            if index == lastUserIndex && !request.images.isEmpty {
                var parts: [[String: Any]] = [["type": "text", "text": message.content]]
                parts += request.images.map {
                    ["type": "image_url", "image_url": ["url": "data:\($0.mediaType);base64,\($0.data.base64EncodedString())"]]
                }
                messages.append(["role": message.role.rawValue, "content": parts])
            } else {
                messages.append(["role": message.role.rawValue, "content": message.content])
            }
        }

        var body: [String: Any] = [
            "model": configuration.model,
            "stream": true,
            "messages": messages,
        ]
        // OpenAI deprecated `max_tokens` for chat models in favour of `max_completion_tokens`;
        // DeepSeek documents `max_tokens`.
        body[configuration.provider == .openAI ? "max_completion_tokens" : "max_tokens"] = request.maxTokens
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error> {
        let configuration = self.configuration
        let session = self.session
        let maxRetries = self.maxRetries
        let urlRequest: URLRequest
        do {
            guard !configuration.apiKey.isEmpty else { throw AIServiceError.missingAPIKey }
            if !request.images.isEmpty && !configuration.provider.supportsImageInput(model: configuration.model) {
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
                    try await Self.run(urlRequest, session: session, configuration: configuration) { text in
                        producedOutput = true
                        continuation.yield(text)
                    }
                    return
                } catch let error as AIServiceError where error.isRetryable && !producedOutput && attempt < maxRetries {
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                }
            }
        }
    }

    private static func run(_ urlRequest: URLRequest, session: URLSession, configuration: Configuration, onText: (String) -> Void) async throws {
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
            throw ProviderErrorClassifier.classify(provider: configuration.provider, model: configuration.model, status: http.statusCode, body: body)
        }

        var sawDone = false
        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                switch ChatCompletionsSSEParser.parse(line: line) {
                case .textDelta(let text):
                    onText(text)
                case .finish(let reason):
                    if reason == "length" { onText("\n\n_[Answer truncated at the length limit.]_") }
                    if reason == "content_filter" { throw AIServiceError.refusal(category: "content_filter") }
                case .done:
                    sawDone = true
                case .error(let message, let code):
                    if code == "insufficient_quota" { throw AIServiceError.insufficientCredit(provider: configuration.provider.shortName, message: message) }
                    if code == "rate_limit_exceeded" { throw AIServiceError.rateLimited(message: message) }
                    throw AIServiceError.http(status: 500, message: message)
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
        guard sawDone else { throw AIServiceError.streamInterrupted }
    }
}
