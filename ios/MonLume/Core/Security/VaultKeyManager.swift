import Foundation
import CryptoKit
import LocalAuthentication

enum VaultKeyError: Error, Equatable {
    case alreadyExists                  // a vault key exists; never overwritten
    case vaultNotFound                  // no vault metadata: first-run
    case keyMissing(version: UInt32)    // metadata says a key should exist but the Keychain doesn't have it
    case inconsistent                   // partial setup that can't be resolved without risking data
    case keychain(KeychainError)
}

/// Owns the lifecycle of vault data-encryption keys (DEKs) in the Keychain. One independent random 256-bit key
/// per vault and key version. It never derives keys from passwords or PINs and never stores a key beside ciphertext.
///
/// A DEK is a normal CryptoKit `SymmetricKey` stored as a Keychain item; it is NOT inside the Secure Enclave.
/// The Keychain item is protected by `.userPresence` (biometrics or device passcode) so reading it requires
/// authentication. Fail closed: a read failure never causes a new key to be generated.
struct VaultKeyManager {
    let keychain: KeychainStoring
    var protection: KeychainProtection = .userPresence

    private struct Meta: Codable { var currentVersion: UInt32 }

    static func keyAccount(_ vaultID: String, _ version: UInt32) -> String { "vault.\(vaultID).key.\(version)" }
    static func metaAccount(_ vaultID: String) -> String { "vault.\(vaultID).meta" }

    /// Version number of the current key, from metadata that needs no authentication.
    /// Throws `.vaultNotFound` only when no metadata exists.
    func currentVersion(vaultID: String) throws -> UInt32 {
        do {
            let d = try keychain.read(account: Self.metaAccount(vaultID), context: nil)
            guard let m = try? JSONDecoder().decode(Meta.self, from: d), m.currentVersion >= 1 else { throw VaultKeyError.inconsistent }
            return m.currentVersion
        } catch KeychainError.notFound { throw VaultKeyError.vaultNotFound }
        catch let e as KeychainError { throw VaultKeyError.keychain(e) }
    }

    func hasVault(vaultID: String) throws -> Bool {
        do { return try keychain.exists(account: Self.metaAccount(vaultID)) }
        catch let e as KeychainError { throw VaultKeyError.keychain(e) }
    }

    /// Creates key version 1. Refuses if a vault already exists. If a half-finished earlier setup left only a key
    /// (no metadata), it's replaced only when `storeIsEmpty` confirms no data could depend on it.
    @discardableResult
    func createVault(vaultID: String, storeIsEmpty: Bool) throws -> SymmetricKey {
        if try hasVault(vaultID: vaultID) { throw VaultKeyError.alreadyExists }
        let keyAccount = Self.keyAccount(vaultID, 1)
        do {
            if try keychain.exists(account: keyAccount) {
                guard storeIsEmpty else { throw VaultKeyError.inconsistent }
                try keychain.delete(account: keyAccount)
            }
            let key = SymmetricKey(size: .bits256)                     // system CSPRNG
            try keychain.add(key.withUnsafeBytes { Data($0) }, account: keyAccount, protection: protection)
            try keychain.add(try JSONEncoder().encode(Meta(currentVersion: 1)), account: Self.metaAccount(vaultID), protection: .deviceOnly)
            return key
        } catch let e as KeychainError { throw VaultKeyError.keychain(e) }
    }

    /// Reads one key version. Requires authentication (pass the context from `DeviceAuthenticating`).
    func loadKey(vaultID: String, version: UInt32, context: LAContext?) throws -> SymmetricKey {
        do {
            let d = try keychain.read(account: Self.keyAccount(vaultID, version), context: context)
            guard d.count == 32 else { throw VaultKeyError.inconsistent }
            return SymmetricKey(data: d)
        } catch KeychainError.notFound { throw VaultKeyError.keyMissing(version: version) }
        catch let e as KeychainError { throw VaultKeyError.keychain(e) }
    }

    /// Adds key version N+1 and makes it current. Older versions stay until `retire`, so records sealed under them
    /// remain readable while they're re-encrypted in batches.
    func beginRotation(vaultID: String) throws -> (version: UInt32, key: SymmetricKey) {
        let current = try currentVersion(vaultID: vaultID)
        let next = current + 1
        let key = SymmetricKey(size: .bits256)
        do {
            try keychain.add(key.withUnsafeBytes { Data($0) }, account: Self.keyAccount(vaultID, next), protection: protection)
            try keychain.update(try JSONEncoder().encode(Meta(currentVersion: next)), account: Self.metaAccount(vaultID))
        } catch let e as KeychainError { throw VaultKeyError.keychain(e) }
        return (next, key)
    }

    /// Deletes an old key version. The caller must have verified that no record, outbox entry or cache still uses it.
    func retire(vaultID: String, version: UInt32) throws {
        guard version < (try currentVersion(vaultID: vaultID)) else { throw VaultKeyError.inconsistent }   // never the current key
        do { try keychain.delete(account: Self.keyAccount(vaultID, version)) }
        catch let e as KeychainError { throw VaultKeyError.keychain(e) }
    }
}
