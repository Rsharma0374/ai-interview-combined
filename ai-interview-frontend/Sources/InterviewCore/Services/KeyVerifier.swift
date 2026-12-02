import Foundation

/// Outcome of verifying an API key against the provider with a real authenticated request.
public enum KeyVerificationResult: Equatable, Sendable {
    case verified(availableModels: [String], note: String?)
    case invalidCredentials
    case insufficientCredit(message: String)
    case modelUnavailable(model: String, availableModels: [String], message: String)
    case permissionDenied(message: String)
    case rateLimited(message: String)
    case network(message: String)
    case providerError(status: Int, message: String)

    public var isVerified: Bool { if case .verified = self { return true } else { return false } }

    public var title: String {
        switch self {
        case .verified: return "Key verified"
        case .invalidCredentials: return "Invalid API key"
        case .insufficientCredit: return "Key works, but the account has no credit or quota"
        case .modelUnavailable: return "Key works, but the selected model is not available"
        case .permissionDenied: return "Key lacks permission"
        case .rateLimited: return "Rate limited; try verifying again shortly"
        case .network: return "Could not reach the provider"
        case .providerError: return "Provider error"
        }
    }

    public var detail: String {
        switch self {
        case .verified(let models, let note):
            return [note, models.isEmpty ? nil : "\(models.count) models available."].compactMap { $0 }.joined(separator: " ")
        case .invalidCredentials:
            return "The provider rejected this key (401). Check that you copied the whole key and that it has not been revoked."
        case .insufficientCredit(let message):
            return "Add credit or a payment method in the provider's console. \(message)"
        case .modelUnavailable(let model, let models, let message):
            let hint = models.isEmpty ? "" : " Available models include: \(models.prefix(6).joined(separator: ", "))."
            return "“\(model)” cannot be used with this key.\(hint) \(message)"
        case .permissionDenied(let message):
            return "The key is valid but not allowed to make this request (403). \(message)"
        case .rateLimited(let message):
            return message
        case .network(let message):
            return "\(message) Check your connection, proxy or firewall."
        case .providerError(let status, let message):
            return "HTTP \(status). \(message)"
        }
    }
}

/// Verifies keys with the cheapest authenticated request each provider documents:
/// - **Anthropic:** `GET /v1/models` (free), then optionally a ≤16-token `POST /v1/messages`
///   to surface billing and model-access problems (may incur a tiny charge).
/// - **OpenAI:** `GET /v1/models` (free), then optionally a ≤16-token chat completion
///   (may incur a tiny charge; billing/quota problems only appear on generation).
/// - **DeepSeek:** `GET /user/balance` (free) and `GET /models` (free). A 1-token test request is
///   sent only when the selected model is not in the list (aliases such as `deepseek-chat`).
///
/// A model missing from the list is not rejected on that basis alone: providers accept aliases
/// and older IDs that their list omits, so when the test request is allowed it decides.
public struct ProviderKeyVerifier: Sendable {
    public static let testRequestMaxTokens = 16

    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public static func costDisclosure(for provider: AIProviderKind, includeTestRequest: Bool) -> String {
        switch provider {
        case .mock:
            return "The mock provider needs no key."
        case .deepSeek:
            return includeTestRequest
                ? "Verification calls DeepSeek's free balance and model-list endpoints. Only if the selected model is not in that list does it send a 1-token test request, which may cost a fraction of a cent."
                : "Verification calls DeepSeek's free balance and model-list endpoints only. No tokens are generated."
        case .anthropic, .openAI:
            return includeTestRequest
                ? "Verification lists models (free), then sends one tiny test request (at most \(testRequestMaxTokens) output tokens) to detect billing and model-access problems. This may incur a charge of a fraction of a cent."
                : "Verification only lists models (free). It confirms the key but cannot detect missing credit, or confirm models that are not in the list."
        }
    }

    static func aliasNote(_ model: String) -> String {
        "“\(model)” is not in the provider's model list, but the provider accepted it (it is probably an alias)."
    }

    static let notListedHint = "It is not in the provider's model list. Pick a listed model, or turn on the test request to check whether the provider accepts it."

    public func verify(provider: AIProviderKind, apiKey: String, model: String, baseURL: URL? = nil, includeTestRequest: Bool = true) async -> KeyVerificationResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .invalidCredentials }
        let base = AIProviderKind.normalizedBaseURL(baseURL ?? provider.defaultBaseURL)
        do {
            switch provider {
            case .mock:
                return .verified(availableModels: ["mock"], note: nil)
            case .anthropic:
                return try await verifyAnthropic(key: key, model: model, base: base, includeTestRequest: includeTestRequest)
            case .openAI:
                return try await verifyOpenAI(key: key, model: model, base: base, includeTestRequest: includeTestRequest)
            case .deepSeek:
                return try await verifyDeepSeek(key: key, model: model, base: base, includeTestRequest: includeTestRequest)
            }
        } catch let error as URLError {
            return .network(message: error.localizedDescription)
        } catch {
            return .network(message: error.localizedDescription)
        }
    }

    // MARK: Anthropic

    private func verifyAnthropic(key: String, model: String, base: URL, includeTestRequest: Bool) async throws -> KeyVerificationResult {
        var list = URLRequest(url: base.appendingPathComponent("v1/models").appending(queryItems: [URLQueryItem(name: "limit", value: "1000")]))
        list.setValue(key, forHTTPHeaderField: "x-api-key")
        list.setValue(AnthropicConfiguration.apiVersion, forHTTPHeaderField: "anthropic-version")
        let (listData, listResponse) = try await send(list)
        guard listResponse.statusCode == 200 else { return classify(.anthropic, model, listResponse.statusCode, listData) }
        let models = modelIDs(listData)
        let listed = models.isEmpty || models.contains(model)
        if !listed && !includeTestRequest { return .modelUnavailable(model: model, availableModels: models, message: Self.notListedHint) }
        guard includeTestRequest else { return .verified(availableModels: models, note: "Model list check only; credit was not tested.") }

        var test = URLRequest(url: base.appendingPathComponent("v1/messages"))
        test.httpMethod = "POST"
        test.setValue(key, forHTTPHeaderField: "x-api-key")
        test.setValue(AnthropicConfiguration.apiVersion, forHTTPHeaderField: "anthropic-version")
        test.setValue("application/json", forHTTPHeaderField: "content-type")
        var body: [String: Any] = [
            "model": model,
            "max_tokens": Self.testRequestMaxTokens,
            "messages": [["role": "user", "content": "Reply with OK."]],
        ]
        if AnthropicConfiguration(model: model, apiKey: key).supportsEffort { body["output_config"] = ["effort": "low"] }
        test.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (testData, testResponse) = try await send(test)
        guard testResponse.statusCode == 200 else { return classify(.anthropic, model, testResponse.statusCode, testData, models: models) }
        return .verified(availableModels: models, note: listed ? "Test request succeeded." : Self.aliasNote(model))
    }

    // MARK: OpenAI

    private func verifyOpenAI(key: String, model: String, base: URL, includeTestRequest: Bool) async throws -> KeyVerificationResult {
        var list = URLRequest(url: base.appendingPathComponent("v1/models"))
        list.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        let (listData, listResponse) = try await send(list)
        guard listResponse.statusCode == 200 else { return classify(.openAI, model, listResponse.statusCode, listData) }
        let models = modelIDs(listData)
        let listed = models.isEmpty || models.contains(model)
        if !listed && !includeTestRequest { return .modelUnavailable(model: model, availableModels: chatModels(models), message: Self.notListedHint) }
        guard includeTestRequest else { return .verified(availableModels: chatModels(models), note: "Model list check only; credit/quota was not tested.") }

        var test = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        test.httpMethod = "POST"
        test.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        test.setValue("application/json", forHTTPHeaderField: "content-type")
        test.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "max_completion_tokens": Self.testRequestMaxTokens,
            "messages": [["role": "user", "content": "Reply with OK."]],
        ] as [String: Any])
        let (testData, testResponse) = try await send(test)
        guard testResponse.statusCode == 200 else { return classify(.openAI, model, testResponse.statusCode, testData, models: chatModels(models)) }
        return .verified(availableModels: chatModels(models), note: listed ? "Test request succeeded." : Self.aliasNote(model))
    }

    // MARK: DeepSeek

    private func verifyDeepSeek(key: String, model: String, base: URL, includeTestRequest: Bool) async throws -> KeyVerificationResult {
        var balance = URLRequest(url: base.appendingPathComponent("user/balance"))
        balance.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        let (balanceData, balanceResponse) = try await send(balance)
        guard balanceResponse.statusCode == 200 else { return classify(.deepSeek, model, balanceResponse.statusCode, balanceData) }
        let balanceJSON = (try? JSONSerialization.jsonObject(with: balanceData)) as? [String: Any]
        let available = balanceJSON?["is_available"] as? Bool ?? true
        let balanceText = ((balanceJSON?["balance_infos"] as? [[String: Any]])?.first).map {
            "Balance: \($0["total_balance"] as? String ?? "?") \($0["currency"] as? String ?? "")."
        }
        if !available { return .insufficientCredit(message: balanceText ?? "") }

        var list = URLRequest(url: base.appendingPathComponent("models"))
        list.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        let (listData, listResponse) = try await send(list)
        guard listResponse.statusCode == 200 else { return classify(.deepSeek, model, listResponse.statusCode, listData) }
        let models = modelIDs(listData)
        if models.isEmpty || models.contains(model) { return .verified(availableModels: models, note: balanceText) }
        guard includeTestRequest else { return .modelUnavailable(model: model, availableModels: models, message: Self.notListedHint) }

        var test = URLRequest(url: base.appendingPathComponent("chat/completions"))
        test.httpMethod = "POST"
        test.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        test.setValue("application/json", forHTTPHeaderField: "content-type")
        test.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "max_tokens": 1,
            "stream": false,
            "messages": [["role": "user", "content": "hi"]],
        ] as [String: Any])
        let (testData, testResponse) = try await send(test)
        guard testResponse.statusCode == 200 else { return classify(.deepSeek, model, testResponse.statusCode, testData, models: models) }
        return .verified(availableModels: models, note: [Self.aliasNote(model), balanceText].compactMap { $0 }.joined(separator: " "))
    }

    // MARK: Helpers

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private func modelIDs(_ data: Data) -> [String] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else { return [] }
        return items.compactMap { $0["id"] as? String }.sorted()
    }

    /// OpenAI's list includes embedding, audio and image models; keep likely chat models for the picker.
    private func chatModels(_ models: [String]) -> [String] {
        let filtered = models.filter { m in
            (m.hasPrefix("gpt-") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") || m.hasPrefix("chatgpt"))
                && !["audio", "realtime", "transcribe", "tts", "image", "search", "embedding"].contains { m.contains($0) }
        }
        return filtered.isEmpty ? models : filtered
    }

    private func classify(_ provider: AIProviderKind, _ model: String, _ status: Int, _ data: Data, models: [String] = []) -> KeyVerificationResult {
        let body = String(decoding: data.prefix(4_000), as: UTF8.self)
        switch ProviderErrorClassifier.classify(provider: provider, model: model, status: status, body: body) {
        case .invalidCredentials: return .invalidCredentials
        case .insufficientCredit(_, let message): return .insufficientCredit(message: message)
        case .modelUnavailable(_, let message): return .modelUnavailable(model: model, availableModels: models, message: message)
        case .permissionDenied(let message): return .permissionDenied(message: message)
        case .rateLimited(let message): return .rateLimited(message: message)
        case .http(let status, let message): return .providerError(status: status, message: message)
        default: return .providerError(status: status, message: body)
        }
    }
}
