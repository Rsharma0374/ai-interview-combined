import Foundation
import Testing
@testable import InterviewCore

/// Optional live checks against the real DeepSeek API through the app's own code paths.
/// Skipped unless DEEPSEEK_API_KEY is set, so normal test runs make no network calls.
///   DEEPSEEK_API_KEY=sk-... ./scripts/test.sh --filter LiveDeepSeek
@Suite("LiveDeepSeek", .enabled(if: !(ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"] ?? "").isEmpty))
struct LiveDeepSeekTests {
    let key = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"] ?? ""

    @Test(arguments: ["deepseek-flash", "deepseek-chat"])
    func verifiesKey(model: String) async {
        let result = await ProviderKeyVerifier().verify(provider: .deepSeek, apiKey: key, model: model)
        #expect(result.isVerified, "\(result.title): \(result.detail)")
    }

    @Test func streamsAnAnswer() async throws {
        let service = ChatCompletionsService(configuration: .init(provider: .deepSeek, model: "deepseek-flash", apiKey: key))
        var request = PromptBuilder.answerSuggestion(question: "Why do you want this role?", category: .general,
                                                     context: InterviewContext(resume: "- Built iOS apps for 3 years"), recentTranscript: "")
        request.maxTokens = 120
        var text = ""
        var chunks = 0
        for try await chunk in service.stream(request) { text += chunk; chunks += 1 }
        #expect(chunks > 1)
        #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func briefStyleProducesShortAnswer() async throws {
        let service = ChatCompletionsService(configuration: .init(provider: .deepSeek, model: "deepseek-flash", apiKey: key))
        let request = PromptBuilder.answerSuggestion(question: "Tell me about yourself.", category: .general,
                                                     context: InterviewContext(resume: "- iOS engineer, 3 years, built a payments app"),
                                                     recentTranscript: "", style: AnswerStyle(length: .brief))
        var text = ""
        for try await chunk in service.stream(request) { text += chunk }
        let words = text.split(whereSeparator: \.isWhitespace).count
        print("LIVE brief answer: \(words) words")
        #expect(words <= AnswerLength.brief.maxWords * 2, "brief answer was \(words) words")
    }

    @Test func invalidKeyIsRejected() async {
        let result = await ProviderKeyVerifier().verify(provider: .deepSeek, apiKey: "sk-invalid-0000", model: "deepseek-flash")
        #expect(result == .invalidCredentials)
    }
}
