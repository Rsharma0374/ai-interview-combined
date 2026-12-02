import Foundation
import Security

public protocol CredentialStore: Sendable {
    func read(account: String) throws -> String?
    func save(_ secret: String, account: String) throws
    func delete(account: String) throws
    /// Whether a secret exists, without reading (decrypting) it. Must never trigger a Keychain prompt.
    func exists(account: String) -> Bool
}

public extension CredentialStore {
    func exists(account: String) -> Bool { ((try? read(account: account)) ?? nil)?.isEmpty == false }
}

public enum CredentialStoreError: LocalizedError, Equatable {
    case keychain(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "Keychain error: \(message)"
        }
    }
}

/// Stores secrets as generic passwords in the user's login Keychain.
/// Secrets are never written to UserDefaults, files or logs.
public struct KeychainCredentialStore: CredentialStore {
    public let service: String

    public init(service: String = "com.example.AIInterviewAssistant") {
        self.service = service
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// Attributes-only lookup. Reading the secret data requires passing the item's access control,
    /// which shows a blocking "wants to use confidential information" prompt whenever the app's code
    /// signature changed; attributes are readable without it, so this is safe to call at launch.
    public func exists(account: String) -> Bool {
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    public func read(account: String) throws -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw CredentialStoreError.keychain(status)
        }
    }

    public func save(_ secret: String, account: String) throws {
        let data = Data(secret.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(account: account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account: account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            add[kSecAttrLabel as String] = "AI Interview Assistant API key"
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw CredentialStoreError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw CredentialStoreError.keychain(status)
        }
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialStoreError.keychain(status) }
    }
}

/// In-memory store for tests and previews.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private var storage: [String: String] = [:]
    private let lock = NSLock()

    public init(_ initial: [String: String] = [:]) { storage = initial }

    public func read(account: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[account]
    }

    public func save(_ secret: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[account] = secret
    }

    public func delete(account: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[account] = nil
    }
}
