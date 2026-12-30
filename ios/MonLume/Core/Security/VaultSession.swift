import Foundation
import CryptoKit
import LocalAuthentication

/// In-memory key material for an unlocked session, readable synchronously (repositories are synchronous) and
/// cleared on lock. `epoch` increments on every unlock/lock so async work can detect that it is stale.
final class VaultKeyring: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [UInt32: SymmetricKey] = [:]
    private var currentVersion: UInt32 = 0
    private var _epoch = 0

    var epoch: Int { lock.lock(); defer { lock.unlock() }; return _epoch }
    var isUnlocked: Bool { lock.lock(); defer { lock.unlock() }; return !keys.isEmpty }
    var current: (version: UInt32, key: SymmetricKey)? {
        lock.lock(); defer { lock.unlock() }
        guard let k = keys[currentVersion] else { return nil }
        return (currentVersion, k)
    }
    func key(version: UInt32) -> SymmetricKey? { lock.lock(); defer { lock.unlock() }; return keys[version] }

    func install(keys new: [UInt32: SymmetricKey], current: UInt32) {
        lock.lock(); defer { lock.unlock() }
        keys = new; currentVersion = current; _epoch += 1
    }
    func clear() {
        lock.lock(); defer { lock.unlock() }
        keys = [:]; currentVersion = 0; _epoch += 1
    }
}

enum VaultState: Equatable {
    case noVault
    case locked
    case unlocked
    case unavailable(String)    // e.g. no device passcode, protected data unavailable
    case keyMissing             // vault data exists but its key doesn't: recovery needed, never regenerate
    case corrupt
    case migrationPending
    case failed(String)
}

/// Owns the unlocked-session lifecycle. Keys exist in memory only between a successful authentication and
/// lock / background-grace expiry / account switch. Swift gives no deterministic zeroisation of every copy;
/// the guarantee is that no reference is retained here after `lock()`.
actor VaultSession {
    let vaultID: String
    nonisolated let keyring = VaultKeyring()
    private let keys: VaultKeyManager
    private let auth: DeviceAuthenticating
    private(set) var state: VaultState

    init(vaultID: String, keys: VaultKeyManager, auth: DeviceAuthenticating) {
        self.vaultID = vaultID; self.keys = keys; self.auth = auth
        self.state = .locked
    }

    /// Checks whether a vault exists. No prompt.
    func refresh() -> VaultState {
        do { state = try keys.hasVault(vaultID: vaultID) ? .locked : .noVault }
        catch { state = .failed("The Keychain couldn't be checked.") }
        return state
    }

    /// First-time setup: requires a device passcode, authenticates, then creates the key. Never overwrites a key.
    func createVault(storeIsEmpty: Bool, reason: String) async -> VaultState {
        guard auth.isDevicePasscodeSet else { state = .unavailable("Set a device passcode in Settings to use the vault."); return state }
        do {
            _ = try await auth.authenticate(reason: reason)
            let key = try keys.createVault(vaultID: vaultID, storeIsEmpty: storeIsEmpty)
            keyring.install(keys: [1: key], current: 1)
            state = .unlocked
        } catch let e as DeviceAuthError { state = Self.state(for: e) }
        catch VaultKeyError.alreadyExists { state = .locked }
        catch { state = .failed("The vault couldn't be created.") }
        return state
    }

    /// Authenticates, then loads every available key version. A missing or unreadable key NEVER creates a new one.
    func unlock(reason: String, hasEncryptedData: Bool) async -> VaultState {
        guard auth.isDevicePasscodeSet else { state = .unavailable("A device passcode is required."); return state }
        do {
            let ctx = try await auth.authenticate(reason: reason)
            let current = try keys.currentVersion(vaultID: vaultID)
            var loaded: [UInt32: SymmetricKey] = [:]
            for v in 1...current {
                do { loaded[v] = try keys.loadKey(vaultID: vaultID, version: v, context: ctx) }
                catch VaultKeyError.keyMissing(let missing) {
                    if missing == current { throw VaultKeyError.keyMissing(version: missing) }   // older retired versions are fine
                }
            }
            keyring.install(keys: loaded, current: current)
            state = .unlocked
        } catch let e as DeviceAuthError { state = Self.state(for: e) }
        catch VaultKeyError.vaultNotFound { state = hasEncryptedData ? .keyMissing : .noVault }
        catch VaultKeyError.keyMissing { state = .keyMissing }
        catch VaultKeyError.keychain(let k) {
            switch k {
            case .interactionNotAllowed: state = .unavailable("Protected data isn't available yet. Unlock the device and try again.")
            case .userCancelled, .authFailed: state = .locked
            default: state = .failed("The Keychain couldn't be read.")
            }
        }
        catch { state = .failed("The vault couldn't be unlocked.") }
        return state
    }

    /// Clears key material. Call on background-grace expiry, explicit lock, logout, account switch, protected-data loss.
    func lock() {
        keyring.clear()
        if state == .unlocked { state = .locked }
    }

    private static func state(for e: DeviceAuthError) -> VaultState {
        switch e {
        case .passcodeNotSet: return .unavailable("Set a device passcode in Settings to use the vault.")
        case .cancelled, .failed: return .locked
        case .lockedOut: return .unavailable("Biometrics are locked out. Use your device passcode.")
        case .unavailable: return .unavailable("Device authentication isn't available.")
        }
    }
}
