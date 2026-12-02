import Foundation
import Testing
@testable import InterviewCore

private let anthropicModels = #"{"data":[{"id":"claude-opus-5-5"},{"id":"claude-sonnet-5-5"}]}"#
private let openAIModels = #"{"data":[{"id":"gpt-5-mini"},{"id":"gpt-4o-mini"},{"id":"text-embedding-3-small"}]}"#
private let deepSeekModels = #"{"data":[{"id":"deepseek-chat"},{"id":"deepseek-reasoner"}]}"#

private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
    var text = ""
    for try await chunk in stream { text += chunk }
    return text
}

private let sampleRequest = PromptBuilder.answerSuggestion(question: "Why this role?", category: .general, context: InterviewContext(), recentTranscript: "")

/// All tests using the shared URL stub run serially.
@Suite("Providers (stubbed HTTP)", .serialized)
struct ProviderStubbedTests {

    // MARK: Key verification

    @Test func anthropicKeyVerifiesWithModelListAndTestRequest() async {
        let session = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, anthropicModels)),
            "POST /v1/messages": .success(.json(200, #"{"type":"message","content":[{"type":"text","text":"OK"}],"stop_reason":"end_turn"}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .anthropic, apiKey: "sk-ant-x", model: "claude-opus-5-5")
        #expect(result.isVerified)
        #expect(result == .verified(availableModels: ["claude-opus-5-5", "claude-sonnet-5-5"], note: "Test request succeeded."))
        let test = try? #require(StubURLProtocol.recordedRequests().last)
        let body = (try? JSONSerialization.jsonObject(with: test?.httpBody ?? Data())) as? [String: Any]
        #expect(body?["max_tokens"] as? Int == ProviderKeyVerifier.testRequestMaxTokens)
        #expect(test?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-x")
    }

    @Test func invalidKeyIsReportedAsInvalidCredentials() async {
        let session = StubURLProtocol.session([
            "GET /v1/models": .success(.json(401, #"{"error":{"message":"Incorrect API key provided","code":"invalid_api_key"}}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .openAI, apiKey: "sk-bad", model: "gpt-5-mini")
        #expect(result == .invalidCredentials)
    }

    @Test func anthropicLowCreditIsDistinguished() async {
        let session = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, anthropicModels)),
            "POST /v1/messages": .success(.json(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .anthropic, apiKey: "k", model: "claude-opus-5-5")
        guard case .insufficientCredit = result else { Issue.record("got \(result)"); return }
    }

    @Test func openAIQuotaVersusRateLimit() async {
        let quota = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, openAIModels)),
            "POST /v1/chat/completions": .success(.json(429, #"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#)),
        ])
        let quotaResult = await ProviderKeyVerifier(session: quota).verify(provider: .openAI, apiKey: "k", model: "gpt-5-mini")
        guard case .insufficientCredit = quotaResult else { Issue.record("got \(quotaResult)"); return }

        let limited = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, openAIModels)),
            "POST /v1/chat/completions": .success(.json(429, #"{"error":{"message":"Rate limit reached","code":"rate_limit_exceeded"}}"#)),
        ])
        let limitedResult = await ProviderKeyVerifier(session: limited).verify(provider: .openAI, apiKey: "k", model: "gpt-5-mini")
        guard case .rateLimited = limitedResult else { Issue.record("got \(limitedResult)"); return }
    }

    @Test func modelMissingFromListWithoutTestRequestIsModelUnavailable() async {
        let session = StubURLProtocol.session(["GET /v1/models": .success(.json(200, openAIModels))])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .openAI, apiKey: "k", model: "gpt-9-ultra", includeTestRequest: false)
        guard case .modelUnavailable(let model, let available, _) = result else { Issue.record("got \(result)"); return }
        #expect(model == "gpt-9-ultra")
        #expect(available == ["gpt-4o-mini", "gpt-5-mini"]) // embeddings filtered out
        #expect(StubURLProtocol.recordedRequests().count == 1) // no paid request when the user turned it off
    }

    @Test func unlistedModelRejectedByProviderIsModelUnavailable() async {
        let session = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, openAIModels)),
            "POST /v1/chat/completions": .success(.json(404, #"{"error":{"message":"The model `gpt-9-ultra` does not exist","code":"model_not_found"}}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .openAI, apiKey: "k", model: "gpt-9-ultra")
        guard case .modelUnavailable(_, let available, _) = result else { Issue.record("got \(result)"); return }
        #expect(available == ["gpt-4o-mini", "gpt-5-mini"])
    }

    /// Regression: DeepSeek's /models lists only current IDs (deepseek-flash, deepseek-v4-pro) but still
    /// accepts the alias deepseek-chat. The app used to reject such keys as "model not available".
    @Test func deepSeekAliasNotInListIsAcceptedAfterTestRequest() async throws {
        let session = StubURLProtocol.session([
            "GET /user/balance": .success(.json(200, #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"5.00"}]}"#)),
            "GET /models": .success(.json(200, #"{"object":"list","data":[{"id":"deepseek-flash"},{"id":"deepseek-v4-pro"}]}"#)),
            "POST /chat/completions": .success(.json(200, #"{"model":"deepseek-flash","choices":[{"message":{"role":"assistant","content":"Hi"},"finish_reason":"length"}]}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .deepSeek, apiKey: "k", model: "deepseek-chat")
        #expect(result.isVerified)
        guard case .verified(let models, let note) = result else { return }
        #expect(models == ["deepseek-flash", "deepseek-v4-pro"])
        #expect(note?.contains("alias") == true)
        let test = try #require(StubURLProtocol.recordedRequests().last)
        let body = try #require(try JSONSerialization.jsonObject(with: test.httpBody ?? Data()) as? [String: Any])
        #expect(body["max_tokens"] as? Int == 1)
    }

    @Test func baseURLCopiedWithV1IsNormalized() async {
        // A base URL copied from Postman ("…/v1") must not produce /v1/v1/... paths.
        let session = StubURLProtocol.session([
            "GET /user/balance": .success(.json(200, #"{"is_available":true}"#)),
            "GET /models": .success(.json(200, #"{"data":[{"id":"deepseek-flash"}]}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session)
            .verify(provider: .deepSeek, apiKey: "k", model: "deepseek-flash", baseURL: URL(string: "https://api.deepseek.com/v1/")!)
        #expect(result.isVerified)
        #expect(StubURLProtocol.recordedRequests().map { $0.url!.path } == ["/user/balance", "/models"])
        #expect(AIProviderKind.normalizedBaseURL(URL(string: "https://api.openai.com/v1")!).absoluteString == "https://api.openai.com")
    }

    @MainActor
    @Test func failedModelCheckStillFillsModelPicker() async throws {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        let session = StubURLProtocol.session([
            "GET /user/balance": .success(.json(200, #"{"is_available":true}"#)),
            "GET /models": .success(.json(200, #"{"data":[{"id":"deepseek-flash"},{"id":"deepseek-v4-pro"}]}"#)),
        ])
        let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore(), keyVerifier: ProviderKeyVerifier(session: session))
        settings.includeVerificationTestRequest = false
        settings.setModel("deepseek-old", for: .deepSeek)
        let result = try await settings.verifyAndSaveKey("k", for: .deepSeek)
        #expect(!result.isVerified)
        #expect(!settings.hasKey(for: .deepSeek))
        #expect(settings.availableModels(for: .deepSeek) == ["deepseek-flash", "deepseek-v4-pro"])
    }

    @Test func openAIModelAccessRestriction() async {
        let session = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, openAIModels)),
            "POST /v1/chat/completions": .success(.json(403, #"{"error":{"message":"Your organization must be verified to use the model `gpt-5-mini`","code":"model_not_found"}}"#)),
        ])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .openAI, apiKey: "k", model: "gpt-5-mini")
        guard case .modelUnavailable = result else { Issue.record("got \(result)"); return }
    }

    @Test func deepSeekDefaultsMatchCurrentModels() {
        #expect(AIProviderKind.deepSeek.defaultModel == "deepseek-flash")
        #expect(AIProviderKind.deepSeek.suggestedModels.contains("deepseek-v4-pro"))
    }

    @Test func deepSeekUsesFreeBalanceEndpoint() async {
        let empty = StubURLProtocol.session([
            "GET /user/balance": .success(.json(200, #"{"is_available":false,"balance_infos":[{"currency":"USD","total_balance":"0.00"}]}"#)),
        ])
        let emptyResult = await ProviderKeyVerifier(session: empty).verify(provider: .deepSeek, apiKey: "k", model: "deepseek-chat")
        guard case .insufficientCredit(let message) = emptyResult else { Issue.record("got \(emptyResult)"); return }
        #expect(message.contains("0.00"))

        let funded = StubURLProtocol.session([
            "GET /user/balance": .success(.json(200, #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"5.00"}]}"#)),
            "GET /models": .success(.json(200, deepSeekModels)),
        ])
        let fundedResult = await ProviderKeyVerifier(session: funded).verify(provider: .deepSeek, apiKey: "k", model: "deepseek-reasoner")
        #expect(fundedResult.isVerified)
        #expect(!StubURLProtocol.recordedRequests().contains { $0.httpMethod == "POST" }) // never generates tokens
    }

    @Test func networkFailureIsReported() async {
        let session = StubURLProtocol.session(["GET /v1/models": .failure(URLError(.notConnectedToInternet))])
        let result = await ProviderKeyVerifier(session: session).verify(provider: .anthropic, apiKey: "k", model: "claude-opus-5-5")
        guard case .network = result else { Issue.record("got \(result)"); return }
    }

    @MainActor
    @Test func verifyAndSaveStoresOnlyVerifiedKeys() async throws {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        let store = InMemoryCredentialStore()

        let bad = StubURLProtocol.session(["GET /v1/models": .success(.json(401, #"{"error":{"message":"bad"}}"#))])
        var settings = AppSettings(defaults: defaults, credentials: store, keyVerifier: ProviderKeyVerifier(session: bad))
        let failed = try await settings.verifyAndSaveKey("sk-bad", for: .anthropic)
        #expect(failed == .invalidCredentials)
        #expect(!settings.hasKey(for: .anthropic))
        #expect(try store.read(account: "anthropic-api-key") == nil)

        let good = StubURLProtocol.session([
            "GET /v1/models": .success(.json(200, anthropicModels)),
            "POST /v1/messages": .success(.json(200, #"{"content":[]}"#)),
        ])
        settings = AppSettings(defaults: defaults, credentials: store, keyVerifier: ProviderKeyVerifier(session: good))
        let ok = try await settings.verifyAndSaveKey("  sk-good  ", for: .anthropic)
        #expect(ok.isVerified)
        #expect(try store.read(account: "anthropic-api-key") == "sk-good")
        #expect(settings.isVerified(.anthropic))
        #expect(settings.availableModels(for: .anthropic) == ["claude-opus-5-5", "claude-sonnet-5-5"])
        // The key is not persisted in ordinary preferences.
        #expect(!(defaults.dictionaryRepresentation().values.contains { "\($0)".contains("sk-good") }))

        // Changing the model invalidates "verified" until reverified.
        settings.setModel("claude-sonnet-5-5", for: .anthropic)
        #expect(!settings.isVerified(.anthropic))
        _ = await settings.reverifyStoredKey(for: .anthropic)
        #expect(settings.isVerified(.anthropic))

        try settings.deleteKey(for: .anthropic)
        #expect(settings.verification(for: .anthropic) == nil)
        #expect(!settings.hasKey(for: .anthropic))
    }

    // MARK: Streaming

    @Test func openAIStreamsAndSendsDocumentedBody() async throws {
        let session = StubURLProtocol.session(["POST /v1/chat/completions": .success(.sse([
            #"data: {"choices":[{"delta":{"role":"assistant","content":""}}]}"#,
            #"data: {"choices":[{"delta":{"content":"Hello"}}]}"#,
            #"data: {"choices":[{"delta":{"content":" world"}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
            "data: [DONE]",
        ]))])
        let service = ChatCompletionsService(configuration: .init(provider: .openAI, model: "gpt-5-mini", apiKey: "sk-o"), session: session)
        #expect(try await collect(service.stream(sampleRequest)) == "Hello world")
        let request = try #require(StubURLProtocol.recordedRequests().first)
        #expect(request.value(forHTTPHeaderField: "authorization") == "Bearer sk-o")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["max_completion_tokens"] as? Int == AnswerStyle.default.length.maxTokens)
        #expect(body["max_tokens"] == nil)
        #expect((body["messages"] as? [[String: Any]])?.first?["role"] as? String == "system")
    }

    @Test func deepSeekIgnoresReasoningContentAndUsesMaxTokens() async throws {
        let session = StubURLProtocol.session(["POST /chat/completions": .success(.sse([
            ": keep-alive",
            #"data: {"choices":[{"delta":{"reasoning_content":"thinking…"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"Answer"}}]}"#,
            "data: [DONE]",
        ]))])
        let service = ChatCompletionsService(configuration: .init(provider: .deepSeek, model: "deepseek-reasoner", apiKey: "k"), session: session)
        #expect(try await collect(service.stream(sampleRequest)) == "Answer")
        let body = try #require(try JSONSerialization.jsonObject(with: StubURLProtocol.recordedRequests().first?.httpBody ?? Data()) as? [String: Any])
        #expect(body["max_tokens"] as? Int == AnswerStyle.default.length.maxTokens)
    }

    @Test func interruptedStreamIsDetected() async {
        let session = StubURLProtocol.session(["POST /v1/chat/completions": .success(.sse([#"data: {"choices":[{"delta":{"content":"Partial"}}]}"#]))])
        let service = ChatCompletionsService(configuration: .init(provider: .openAI, model: "gpt-5-mini", apiKey: "k"), session: session, maxRetries: 0)
        await #expect(throws: AIServiceError.streamInterrupted) { _ = try await collect(service.stream(sampleRequest)) }
    }

    @Test func providerErrorsDuringGenerationAreClassified() async {
        let session = StubURLProtocol.session(["POST /chat/completions": .success(.json(402, #"{"error":{"message":"Insufficient Balance"}}"#))])
        let service = ChatCompletionsService(configuration: .init(provider: .deepSeek, model: "deepseek-chat", apiKey: "k"), session: session)
        await #expect(throws: AIServiceError.insufficientCredit(provider: "DeepSeek", message: "Insufficient Balance")) {
            _ = try await collect(service.stream(sampleRequest))
        }

        let unauthorized = StubURLProtocol.session(["POST /v1/messages": .success(.json(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))])
        let anthropic = AnthropicService(configuration: AnthropicConfiguration(apiKey: "k"), session: unauthorized)
        await #expect(throws: AIServiceError.invalidCredentials(provider: "Anthropic")) {
            _ = try await collect(anthropic.stream(sampleRequest))
        }
    }

    @Test func anthropicStreamsTextDeltas() async throws {
        let session = StubURLProtocol.session(["POST /v1/messages": .success(.sse([
            "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{}}",
            "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}",
            "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}",
            "event: message_stop\ndata: {\"type\":\"message_stop\"}",
        ]))])
        let service = AnthropicService(configuration: AnthropicConfiguration(apiKey: "k"), session: session)
        #expect(try await collect(service.stream(sampleRequest)) == "Hi")
    }

    @Test func imagesAreSentInEachProvidersFormatAndRefusedWhereUnsupported() async throws {
        var request = sampleRequest
        request.images = [AIImage(data: Data([0xFF, 0xD8, 0xFF]))]

        let anthropicBody = AnthropicService.messagesJSON(for: request)
        let blocks = try #require(anthropicBody.last?["content"] as? [[String: Any]])
        #expect(blocks.first?["type"] as? String == "image")

        let openAI = ChatCompletionsService(configuration: .init(provider: .openAI, model: "gpt-4o-mini", apiKey: "k"))
        let body = try #require(try JSONSerialization.jsonObject(with: try openAI.makeURLRequest(for: request).httpBody!) as? [String: Any])
        let parts = try #require((body["messages"] as? [[String: Any]])?.last?["content"] as? [[String: Any]])
        #expect(parts.contains { $0["type"] as? String == "image_url" })

        let deepSeek = ChatCompletionsService(configuration: .init(provider: .deepSeek, model: "deepseek-chat", apiKey: "k"))
        await #expect(throws: AIServiceError.imagesNotSupported(model: "deepseek-chat")) { _ = try await collect(deepSeek.stream(request)) }
    }
}

@Suite("Provider error classification")
struct ProviderErrorClassifierTests {
    @Test func mapsStatusesPerProvider() {
        #expect(ProviderErrorClassifier.classify(provider: .openAI, model: "m", status: 401, body: "") == .invalidCredentials(provider: "OpenAI"))
        #expect(ProviderErrorClassifier.classify(provider: .deepSeek, model: "m", status: 402, body: #"{"error":{"message":"Insufficient Balance"}}"#)
                == .insufficientCredit(provider: "DeepSeek", message: "Insufficient Balance"))
        #expect(ProviderErrorClassifier.classify(provider: .anthropic, model: "claude-x", status: 404, body: #"{"type":"error","error":{"type":"not_found_error","message":"model: claude-x"}}"#)
                == .modelUnavailable(model: "claude-x", message: "model: claude-x"))
        #expect(ProviderErrorClassifier.classify(provider: .anthropic, model: "m", status: 403, body: #"{"error":{"type":"permission_error","message":"nope"}}"#)
                == .permissionDenied(message: "nope"))
        #expect(ProviderErrorClassifier.classify(provider: .anthropic, model: "m", status: 529, body: #"{"error":{"type":"overloaded_error","message":"Overloaded"}}"#).isRetryable)
    }

    @Test func imageSupportPerModel() {
        #expect(AIProviderKind.anthropic.supportsImageInput(model: "claude-opus-5-5"))
        #expect(AIProviderKind.openAI.supportsImageInput(model: "gpt-4o-mini"))
        #expect(!AIProviderKind.openAI.supportsImageInput(model: "gpt-4o-mini-transcribe"))
        #expect(!AIProviderKind.openAI.supportsImageInput(model: "o3-mini"))
        #expect(!AIProviderKind.deepSeek.supportsImageInput(model: "deepseek-chat"))
    }

    @Test func chatCompletionsParser() {
        #expect(ChatCompletionsSSEParser.parse(line: "data: [DONE]") == .done)
        #expect(ChatCompletionsSSEParser.parse(line: ": keep-alive") == .ignored)
        #expect(ChatCompletionsSSEParser.parse(line: #"data: {"error":{"message":"x","code":"insufficient_quota"}}"#) == .error(message: "x", code: "insufficient_quota"))
        #expect(ChatCompletionsSSEParser.parse(line: #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#) == .finish(reason: "length"))
    }
}

@MainActor
@Suite("Switching away from the mock")
struct MockSwitchTests {
    /// Regression: a verified key was saved while answers kept coming from the mock, because the active
    /// provider was never switched. The app must know which provider is ready, and switching must still
    /// require the provider's data-sharing consent.
    @Test func storedKeyIsOfferedButNotUsedWithoutConsent() throws {
        let defaults = UserDefaults(suiteName: "tests-\(UUID().uuidString)")!
        let store = InMemoryCredentialStore()
        let settings = AppSettings(defaults: defaults, credentials: store)
        #expect(settings.providerWithStoredKey == nil)
        try store.save("sk-x", account: AIProviderKind.deepSeek.keychainAccount)
        settings.refreshKeyStatus()
        #expect(settings.provider == .mock)                       // saving a key alone doesn't switch
        #expect(settings.providerWithStoredKey == .deepSeek)      // …but the app can offer it
        #expect(try settings.makeAIService() is MockAIService)

        settings.provider = .deepSeek
        #expect(throws: AIServiceError.consentRequired(provider: AIProviderKind.deepSeek.displayName)) { try settings.makeAIService() }
        settings.grantConsent(for: .deepSeek)                      // nothing is sent until consent is given
        #expect(try settings.makeAIService() is ChatCompletionsService)
    }
}
