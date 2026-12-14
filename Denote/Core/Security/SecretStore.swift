import Foundation
import Security

enum SecretStoreError: LocalizedError, Equatable {
    case missingEntitlement
    case unexpectedStatus(OSStatus)
    case interactionNotAllowed

    var errorDescription: String? {
        switch self {
        case .missingEntitlement:
            return "The Keychain is unavailable for this signed copy of Denote (missing keychain entitlement). "
                + "API keys cannot be saved securely. Re-sign the app with a profile that allows keychain access, "
                + "then enter the key again. Denote never stores keys in plain text."
        case .interactionNotAllowed:
            return "The Keychain is locked. Unlock your device and try again."
        case .unexpectedStatus(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "Keychain error \(status): \(message)"
        }
    }
}

/// Secrets live only in the Keychain (never SwiftData, UserDefaults, exports or backups).
protocol SecretStore: AnyObject {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
}

final class KeychainSecretStore: SecretStore {
    let service: String

    init(service: String = "dev.denby.denote.secrets") {
        self.service = service
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read(account: String) throws -> String? {
        var query = baseQuery(account)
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
            throw Self.map(status)
        }
    }

    func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery(account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account)
            add.merge(update) { $1 }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Self.map(addStatus) }
        } else if status != errSecSuccess {
            throw Self.map(status)
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.map(status) }
    }

    static func map(_ status: OSStatus) -> SecretStoreError {
        switch status {
        case errSecMissingEntitlement: return .missingEntitlement
        case errSecInteractionNotAllowed: return .interactionNotAllowed
        default: return .unexpectedStatus(status)
        }
    }
}

/// Volatile store for tests and UI testing. Not used for real secrets.
final class InMemorySecretStore: SecretStore {
    private var values: [String: String] = [:]
    var failure: SecretStoreError?

    init() {}

    func read(account: String) throws -> String? {
        if let failure { throw failure }
        return values[account]
    }

    func write(_ value: String, account: String) throws {
        if let failure { throw failure }
        values[account] = value
    }

    func delete(account: String) throws {
        if let failure { throw failure }
        values[account] = nil
    }
}
