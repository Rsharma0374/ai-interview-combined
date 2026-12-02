import Foundation
import Observation

public enum AppearanceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum ShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case startOrResume, pause, stop, togglePanel, increaseFont, decreaseFont

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .startOrResume: return "Start / resume session"
        case .pause: return "Pause session"
        case .stop: return "Stop session"
        case .togglePanel: return "Show / hide floating panel"
        case .increaseFont: return "Increase font size"
        case .decreaseFont: return "Decrease font size"
        }
    }
}

/// A single-character key plus modifiers. Mapped to SwiftUI `KeyboardShortcut` in the app target.
public struct ShortcutBinding: Codable, Equatable, Sendable {
    public var key: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public var displayString: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        return s + key.uppercased()
    }

    public var isValid: Bool { key.count == 1 && (command || control || option) }

    public static let defaults: [ShortcutAction: ShortcutBinding] = [
        .startOrResume: ShortcutBinding(key: "r", shift: true),
        .pause: ShortcutBinding(key: "p", shift: true),
        .stop: ShortcutBinding(key: "x", shift: true),
        .togglePanel: ShortcutBinding(key: "f", shift: true),
        .increaseFont: ShortcutBinding(key: "="),
        .decreaseFont: ShortcutBinding(key: "-"),
    ]
}

public enum AnswerMode: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Detected questions wait in a review list until the user answers, edits or dismisses them.
    case review
    /// Detected questions are answered immediately (duplicates are still suppressed).
    case auto

    public var id: String { rawValue }
    public var displayName: String { self == .review ? "Review before answering" : "Auto-answer" }
}

/// Non-secret record of the last verification of the key currently stored for a provider.
public struct ProviderVerification: Codable, Equatable, Sendable {
    public var verified: Bool
    public var title: String
    public var detail: String
    public var model: String
    public var checkedAt: Date
    public var availableModels: [String]
}

/// Non-secret preferences, persisted in UserDefaults. API keys live in the Keychain only.
@MainActor
@Observable
public final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let credentials: CredentialStore
    @ObservationIgnored private let keyVerifier: ProviderKeyVerifier

    public static let effortLevels = ["low", "medium", "high", "xhigh", "max"]
    public static var externalProviders: [AIProviderKind] { AIProviderKind.allCases.filter(\.sendsDataExternally) }

    // MARK: Provider
    public var provider: AIProviderKind { didSet { save(provider.rawValue, "provider") } }
    /// Selected model per provider (keyed by provider raw value).
    public private(set) var providerModels: [String: String] { didSet { save(providerModels, "providerModels") } }
    /// Optional HTTPS base-URL override per provider.
    public private(set) var providerBaseURLs: [String: String] { didSet { save(providerBaseURLs, "providerBaseURLs") } }
    /// Anthropic effort (`output_config.effort`). Not used by other providers.
    public var effort: String { didSet { save(effort, "effort") } }
    /// Providers whose data-sharing disclosure the user has accepted.
    public var consentedProviders: Set<String> { didSet { save(Array(consentedProviders), "consentedProviders") } }
    /// Purpose and length applied to every answer, whichever provider is active.
    public var answerStyle: AnswerStyle { didSet { saveAnswerStyle() } }
    /// Whether verification includes a tiny paid test request (OpenAI, Anthropic).
    public var includeVerificationTestRequest: Bool { didSet { save(includeVerificationTestRequest, "includeVerificationTestRequest") } }

    /// Whether a key exists per provider; the keys themselves are never held in this object.
    public private(set) var keyPresence: [String: Bool] = [:]
    public private(set) var verifications: [String: ProviderVerification] { didSet { saveVerifications() } }
    public private(set) var verifyingProvider: AIProviderKind?
    /// Model IDs returned by each provider's model-list endpoint (non-secret), for the model picker.
    public private(set) var fetchedModels: [String: [String]] { didSet { save(fetchedModels, "providerFetchedModels") } }

    // MARK: Appearance & shortcuts
    public var fontSize: Double { didSet { save(fontSize, "fontSize") } }
    public var appearance: AppearanceMode { didSet { save(appearance.rawValue, "appearance") } }
    public var shortcuts: [ShortcutAction: ShortcutBinding] { didSet { saveShortcuts() } }

    // MARK: Audio
    /// Consent to Apple's server-based recognition when on-device recognition is unavailable.
    public var allowCloudSpeech: Bool { didSet { save(allowCloudSpeech, "allowCloudSpeech") } }
    public var autoDetectQuestions: Bool { didSet { save(autoDetectQuestions, "autoDetectQuestions") } }
    public var speechLocaleIdentifier: String { didSet { save(speechLocaleIdentifier, "speechLocale") } }
    public var audioAnswerMode: AnswerMode { didSet { save(audioAnswerMode.rawValue, "audioAnswerMode") } }

    // MARK: Screen
    public var screenAnswerMode: AnswerMode { didSet { save(screenAnswerMode.rawValue, "screenAnswerMode") } }
    /// Seconds between captures in automatic monitoring.
    public var screenCaptureInterval: Double { didSet { save(screenCaptureInterval, "screenCaptureInterval") } }
    /// Minimum seconds between automatic answers from screen monitoring.
    public var screenCooldown: Double { didSet { save(screenCooldown, "screenCooldown") } }
    /// Consent to send screenshots (instead of OCR text only) to image-capable models.
    public var allowScreenshotUpload: Bool { didSet { save(allowScreenshotUpload, "allowScreenshotUpload") } }

    public init(defaults: UserDefaults = .standard,
                credentials: CredentialStore = KeychainCredentialStore(),
                keyVerifier: ProviderKeyVerifier = ProviderKeyVerifier()) {
        self.defaults = defaults
        self.credentials = credentials
        self.keyVerifier = keyVerifier
        provider = AIProviderKind(rawValue: defaults.string(forKey: "provider") ?? "") ?? .mock

        var models = defaults.dictionary(forKey: "providerModels") as? [String: String] ?? [:]
        if models[AIProviderKind.anthropic.rawValue] == nil, let legacy = defaults.string(forKey: "anthropicModel") {
            models[AIProviderKind.anthropic.rawValue] = legacy // migrate pre-multi-provider setting
        }
        providerModels = models
        var urls = defaults.dictionary(forKey: "providerBaseURLs") as? [String: String] ?? [:]
        if urls[AIProviderKind.anthropic.rawValue] == nil, let legacy = defaults.string(forKey: "anthropicBaseURL"),
           legacy != AIProviderKind.anthropic.defaultBaseURL.absoluteString {
            urls[AIProviderKind.anthropic.rawValue] = legacy
        }
        providerBaseURLs = urls
        effort = defaults.string(forKey: "effort") ?? "low"
        consentedProviders = Set(defaults.stringArray(forKey: "consentedProviders") ?? [])
        includeVerificationTestRequest = defaults.object(forKey: "includeVerificationTestRequest") as? Bool ?? true
        if let data = defaults.data(forKey: "answerStyle"), let style = try? JSONDecoder().decode(AnswerStyle.self, from: data) {
            answerStyle = style
        } else {
            answerStyle = .default
        }
        fetchedModels = defaults.dictionary(forKey: "providerFetchedModels") as? [String: [String]] ?? [:]
        if let data = defaults.data(forKey: "providerVerifications"),
           let decoded = try? JSONDecoder().decode([String: ProviderVerification].self, from: data) {
            verifications = decoded
        } else {
            verifications = [:]
        }

        let storedFont = defaults.double(forKey: "fontSize")
        fontSize = storedFont > 0 ? storedFont : 14
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        if let data = defaults.data(forKey: "shortcuts"),
           let decoded = try? JSONDecoder().decode([String: ShortcutBinding].self, from: data) {
            var map = ShortcutBinding.defaults
            for (key, value) in decoded { if let action = ShortcutAction(rawValue: key) { map[action] = value } }
            shortcuts = map
        } else {
            shortcuts = ShortcutBinding.defaults
        }

        allowCloudSpeech = defaults.object(forKey: "allowCloudSpeech") as? Bool ?? false
        autoDetectQuestions = defaults.object(forKey: "autoDetectQuestions") as? Bool ?? true
        speechLocaleIdentifier = defaults.string(forKey: "speechLocale") ?? Locale.current.identifier
        audioAnswerMode = AnswerMode(rawValue: defaults.string(forKey: "audioAnswerMode") ?? "") ?? .review

        screenAnswerMode = AnswerMode(rawValue: defaults.string(forKey: "screenAnswerMode") ?? "") ?? .review
        let interval = defaults.double(forKey: "screenCaptureInterval")
        screenCaptureInterval = interval > 0 ? interval : 5
        let cooldown = defaults.double(forKey: "screenCooldown")
        screenCooldown = cooldown > 0 ? cooldown : 15
        allowScreenshotUpload = defaults.object(forKey: "allowScreenshotUpload") as? Bool ?? false

        refreshKeyStatus()
        // An external provider without accepted disclosure is never used silently.
        if provider.sendsDataExternally && !hasConsented(to: provider) { provider = .mock }
    }

    // MARK: Models & URLs

    public func model(for provider: AIProviderKind) -> String {
        providerModels[provider.rawValue].flatMap { $0.isEmpty ? nil : $0 } ?? provider.defaultModel
    }

    public func setModel(_ model: String, for provider: AIProviderKind) {
        providerModels[provider.rawValue] = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var currentModel: String { model(for: provider) }

    public func baseURLString(for provider: AIProviderKind) -> String {
        providerBaseURLs[provider.rawValue] ?? provider.defaultBaseURL.absoluteString
    }

    public func setBaseURL(_ value: String, for provider: AIProviderKind) {
        providerBaseURLs[provider.rawValue] = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only HTTPS overrides are honoured; anything else falls back to the provider's documented URL.
    public func baseURL(for provider: AIProviderKind) -> URL {
        let url = URL(string: baseURLString(for: provider)).flatMap { $0.scheme == "https" && $0.host != nil ? $0 : nil } ?? provider.defaultBaseURL
        return AIProviderKind.normalizedBaseURL(url)
    }

    /// Models the provider reported in the most recent verification attempt (even one that failed on
    /// the model check), else the last stored verification, else the built-in suggestions.
    public func availableModels(for provider: AIProviderKind) -> [String] {
        if let fetched = fetchedModels[provider.rawValue], !fetched.isEmpty { return fetched }
        let verified = verifications[provider.rawValue]?.availableModels ?? []
        return verified.isEmpty ? provider.suggestedModels : verified
    }

    public var currentModelSupportsImages: Bool { provider.supportsImageInput(model: currentModel) }

    // MARK: Consent

    public func hasConsented(to provider: AIProviderKind) -> Bool {
        !provider.sendsDataExternally || consentedProviders.contains(provider.rawValue)
    }

    public func grantConsent(for provider: AIProviderKind) { consentedProviders.insert(provider.rawValue) }

    /// Revoking consent for the active provider switches to the offline mock, never to another external provider.
    public func revokeConsent(for provider: AIProviderKind) {
        consentedProviders.remove(provider.rawValue)
        if self.provider == provider { self.provider = .mock }
    }

    // MARK: API keys (Keychain) and verification

    public func hasKey(for provider: AIProviderKind) -> Bool { keyPresence[provider.rawValue] ?? false }

    public func verification(for provider: AIProviderKind) -> ProviderVerification? { verifications[provider.rawValue] }

    /// True when the stored key passed verification for the currently selected model.
    public func isVerified(_ provider: AIProviderKind) -> Bool {
        guard let v = verifications[provider.rawValue] else { return false }
        return v.verified && v.model == model(for: provider)
    }

    /// An external provider with a stored key (verified ones first). Offered when the mock is active.
    public var providerWithStoredKey: AIProviderKind? {
        let withKeys = Self.externalProviders.filter { hasKey(for: $0) }
        return withKeys.first { isVerified($0) } ?? withKeys.first
    }

    public func refreshKeyStatus() {
        var presence: [String: Bool] = [:]
        for provider in Self.externalProviders {
            // Attributes only: never decrypts the key, so launching can't block on a Keychain prompt.
            presence[provider.rawValue] = credentials.exists(account: provider.keychainAccount)
        }
        keyPresence = presence
    }

    /// Verifies `key` with a real authenticated request and stores it in the Keychain only if it passes.
    /// A failed attempt leaves any previously stored key and its status untouched.
    @discardableResult
    public func verifyAndSaveKey(_ key: String, for provider: AIProviderKind) async throws -> KeyVerificationResult {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = await runVerification(provider: provider, key: trimmed)
        if result.isVerified {
            try credentials.save(trimmed, account: provider.keychainAccount)
            record(result, for: provider) // replaces the previous key's status
            refreshKeyStatus()
        }
        return result
    }

    /// Re-checks the stored key (for example after changing the model or adding credit).
    @discardableResult
    public func reverifyStoredKey(for provider: AIProviderKind) async -> KeyVerificationResult? {
        guard let key = try? credentials.read(account: provider.keychainAccount), !key.isEmpty else { return nil }
        verifications[provider.rawValue] = nil
        let result = await runVerification(provider: provider, key: key)
        record(result, for: provider)
        return result
    }

    public func deleteKey(for provider: AIProviderKind) throws {
        try credentials.delete(account: provider.keychainAccount)
        verifications[provider.rawValue] = nil
        fetchedModels[provider.rawValue] = nil
        refreshKeyStatus()
    }

    private func runVerification(provider: AIProviderKind, key: String) async -> KeyVerificationResult {
        verifyingProvider = provider
        defer { verifyingProvider = nil }
        let result = await keyVerifier.verify(provider: provider, apiKey: key, model: model(for: provider),
                                              baseURL: baseURL(for: provider), includeTestRequest: includeVerificationTestRequest)
        // The key authenticated if the provider returned its model list; offer those models in the picker.
        switch result {
        case .verified(let models, _) where !models.isEmpty: fetchedModels[provider.rawValue] = models
        case .modelUnavailable(_, let models, _) where !models.isEmpty: fetchedModels[provider.rawValue] = models
        default: break
        }
        return result
    }

    private func record(_ result: KeyVerificationResult, for provider: AIProviderKind) {
        var models: [String] = []
        switch result {
        case .verified(let list, _): models = list
        case .modelUnavailable(_, let list, _): models = list
        default: models = verifications[provider.rawValue]?.availableModels ?? []
        }
        verifications[provider.rawValue] = ProviderVerification(
            verified: result.isVerified, title: result.title, detail: result.detail,
            model: model(for: provider), checkedAt: Date(), availableModels: models)
    }

    // MARK: Service factory

    /// Builds the service for the selected provider. Throws instead of falling back to another provider,
    /// so content is only ever sent where the user chose.
    public func makeAIService() throws -> AIResponseService {
        if provider == .mock { return MockAIService() }
        guard hasConsented(to: provider) else { throw AIServiceError.consentRequired(provider: provider.displayName) }
        guard let key = try credentials.read(account: provider.keychainAccount), !key.isEmpty else { throw AIServiceError.missingAPIKey }
        switch provider {
        case .mock:
            return MockAIService()
        case .anthropic:
            return AnthropicService(configuration: AnthropicConfiguration(baseURL: baseURL(for: .anthropic), model: model(for: .anthropic), effort: effort, apiKey: key))
        case .openAI, .deepSeek:
            return ChatCompletionsService(configuration: .init(provider: provider, baseURL: baseURL(for: provider), model: model(for: provider), apiKey: key))
        }
    }

    public var providerStatusText: String {
        provider == .mock ? "Mock (offline)" : "\(provider.shortName) · \(currentModel)"
    }

    public func adjustFont(by delta: Double) { fontSize = min(28, max(10, fontSize + delta)) }

    public func resetShortcuts() { shortcuts = ShortcutBinding.defaults }

    // MARK: Persistence

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }

    private func saveAnswerStyle() {
        var style = answerStyle
        style.customPurpose = String(style.customPurpose.prefix(AnswerStyle.maxCustomPurposeCharacters))
        if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: "answerStyle") }
    }

    private func saveVerifications() {
        if let data = try? JSONEncoder().encode(verifications) { defaults.set(data, forKey: "providerVerifications") }
    }

    private func saveShortcuts() {
        let encodable = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(encodable) { defaults.set(data, forKey: "shortcuts") }
    }
}
