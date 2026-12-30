import Foundation
import LocalAuthentication

enum DeviceAuthError: Error, Equatable {
    case passcodeNotSet
    case cancelled
    case failed
    case lockedOut
    case unavailable
}

protocol DeviceAuthenticating {
    /// True when the device has a passcode. A real vault requires one.
    var isDevicePasscodeSet: Bool { get }
    /// Face ID / Touch ID with the system passcode as fallback. The returned context can be passed to the Keychain
    /// so one authentication unlocks the key without a second prompt.
    func authenticate(reason: String) async throws -> LAContext
}

struct SystemDeviceAuthentication: DeviceAuthenticating {
    var isDevicePasscodeSet: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0       // every unlock is a fresh authentication
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw (error as? LAError).map(Self.map) ?? DeviceAuthError.unavailable
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw DeviceAuthError.failed }
            return context
        } catch let e as LAError {
            throw Self.map(e)
        }
    }

    static func map(_ e: LAError) -> DeviceAuthError {
        switch e.code {
        case .passcodeNotSet: return .passcodeNotSet
        case .userCancel, .appCancel, .systemCancel: return .cancelled
        case .biometryLockout: return .lockedOut
        case .authenticationFailed: return .failed
        default: return .unavailable
        }
    }
}

/// Test double. No real prompt.
struct FakeDeviceAuthentication: DeviceAuthenticating {
    var passcodeSet = true
    var result: Result<Void, DeviceAuthError> = .success(())
    var isDevicePasscodeSet: Bool { passcodeSet }
    func authenticate(reason: String) async throws -> LAContext {
        if case .failure(let e) = result { throw e }
        return LAContext()
    }
}
