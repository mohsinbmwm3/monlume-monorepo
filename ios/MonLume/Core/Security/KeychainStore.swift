import Foundation
import Security
import LocalAuthentication

enum KeychainError: Error, Equatable {
    case notFound
    case duplicate
    case interactionNotAllowed      // device locked / authentication UI not allowed
    case authFailed
    case userCancelled
    case unexpectedData
    case accessControlCreation
    case unhandled(Int32)           // OSStatus only; never include item contents

    static func from(_ status: OSStatus) -> KeychainError {
        switch status {
        case errSecItemNotFound: return .notFound
        case errSecDuplicateItem: return .duplicate
        case errSecInteractionNotAllowed: return .interactionNotAllowed
        case errSecAuthFailed: return .authFailed
        case errSecUserCanceled: return .userCancelled
        default: return .unhandled(status)
        }
    }
}

enum KeychainProtection: Equatable {
    /// kSecAttrAccessibleWhenUnlockedThisDeviceOnly. Non-synchronizable, never leaves this device or its backups.
    case deviceOnly
    /// Same accessibility plus SecAccessControl `.userPresence`: biometrics or the device passcode is required on
    /// every read. Does not depend on the current biometric set, so re-enrolling Face ID doesn't invalidate the item.
    case userPresence
    /// kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly. For the OAuth refresh token, which a background refresh may need.
    case afterFirstUnlockDeviceOnly
}

protocol KeychainStoring {
    /// Fails with `.duplicate` if the account already exists. Never overwrites.
    func add(_ data: Data, account: String, protection: KeychainProtection) throws
    /// Replaces the data of an existing item's value. Fails with `.notFound` if absent.
    func update(_ data: Data, account: String) throws
    /// `.notFound` only when the item truly doesn't exist; every other failure is a distinct error.
    func read(account: String, context: LAContext?) throws -> Data
    /// Existence without prompting. A protected item that needs authentication still counts as existing.
    func exists(account: String) throws -> Bool
    func delete(account: String) throws
}

/// Security.framework generic-password items for MonLume. Service name is explicit. No access group is set
/// (that needs an entitlement); items are private to this app. Synchronizable is explicitly false.
struct SystemKeychainStore: KeychainStoring {
    var service = "app.monlume.vault"

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    func add(_ data: Data, account: String, protection: KeychainProtection) throws {
        var q = base(account)
        q[kSecValueData as String] = data
        switch protection {
        case .deviceOnly:
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .afterFirstUnlockDeviceOnly:
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .userPresence:
            var error: Unmanaged<CFError>?
            guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error) else {
                throw KeychainError.accessControlCreation
            }
            q[kSecAttrAccessControl as String] = ac          // set INSTEAD of kSecAttrAccessible, not alongside it
        }
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.from(status) }
    }

    func update(_ data: Data, account: String) throws {
        let status = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else { throw KeychainError.from(status) }
    }

    func read(account: String, context: LAContext?) throws -> Data {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context { q[kSecUseAuthenticationContext as String] = context }
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess else { throw KeychainError.from(status) }
        guard let data = out as? Data else { throw KeychainError.unexpectedData }
        return data
    }

    func exists(account: String) throws -> Bool {
        var q = base(account)
        q[kSecReturnAttributes as String] = true
        let ctx = LAContext(); ctx.interactionNotAllowed = true       // never prompt just to check existence
        q[kSecUseAuthenticationContext as String] = ctx
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        switch status {
        case errSecSuccess, errSecInteractionNotAllowed: return true
        case errSecItemNotFound: return false
        default: throw KeychainError.from(status)
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(base(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.from(status) }
    }
}

/// In-memory keychain for tests and previews, with failure injection. Never used for real keys.
final class InMemoryKeychain: KeychainStoring {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    /// Errors to throw for the next call of each kind, for fail-closed tests.
    var failNextRead: KeychainError?
    var failNextAdd: KeychainError?

    func add(_ data: Data, account: String, protection: KeychainProtection) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = failNextAdd { failNextAdd = nil; throw e }
        guard items[account] == nil else { throw KeychainError.duplicate }
        items[account] = data
    }
    func update(_ data: Data, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard items[account] != nil else { throw KeychainError.notFound }
        items[account] = data
    }
    func read(account: String, context: LAContext?) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if let e = failNextRead { failNextRead = nil; throw e }
        guard let d = items[account] else { throw KeychainError.notFound }
        return d
    }
    func exists(account: String) throws -> Bool { lock.lock(); defer { lock.unlock() }; return items[account] != nil }
    func delete(account: String) throws { lock.lock(); defer { lock.unlock() }; items[account] = nil }
    var accounts: [String] { lock.lock(); defer { lock.unlock() }; return Array(items.keys).sorted() }
}
