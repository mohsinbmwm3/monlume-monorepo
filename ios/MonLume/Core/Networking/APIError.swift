import Foundation

/// Every failure the networking layer can report. Nothing here carries response bodies, tokens or amounts.
enum APIError: Error, Equatable {
    // Request could not be built or was refused before sending.
    case invalidRequest(String)             // which part was invalid (never its value)
    case notConfigured
    case insecureEndpoint

    // Transport
    case offline
    case timedOut
    case cancelled
    case transport(Int)                     // URLError code

    // HTTP outcomes
    case unauthenticated
    case forbidden(Forbidden)
    case validation([Issue])
    case notFound
    case notImplemented
    case resyncRequired                     // 410: the cursor is no longer valid; fetch a snapshot
    case consentOutdated                    // the server needs consent to a newer text than this app version shows
    case wipeInProgress                     // 409: cloud data removal hasn't finished
    case exportExpired                      // 410 on an export page
    case rateLimited(retryAfter: TimeInterval?)
    case server(status: Int, code: String?, requestID: String?)
    case unexpectedStatus(Int)

    // Response problems
    case malformedResponse
    case responseTooLarge
    case unsupportedSchema(Int)

    struct Issue: Equatable { var path: String; var code: String }

    enum Forbidden: Equatable {
        case syncNotEnabled, insufficientScope, reauthRequired, accountFrozen, accountDeleted, other
    }

    /// Plain-language text for the app. The server's `message` is never shown; only its `code` is mapped.
    var userMessage: String {
        switch self {
        case .offline: return "You're offline. MonLume still works with the data on this device."
        case .timedOut: return "The server took too long to answer. Try again."
        case .cancelled: return "Cancelled."
        case .notConfigured: return "This environment isn't set up yet."
        case .insecureEndpoint: return "This connection isn't secure, so MonLume won't use it."
        case .unauthenticated: return "Sign in to continue."
        case .forbidden(.syncNotEnabled): return "Cloud sync is off. Turn it on to see server insights."
        case .forbidden(.reauthRequired): return "Sign in again to continue."
        case .forbidden(.accountFrozen), .forbidden(.accountDeleted): return "This account can't be used right now."
        case .forbidden: return "You don't have access to this."
        case .validation: return "The request wasn't valid."
        case .notFound: return "That wasn't found."
        case .notImplemented: return "This feature isn't available yet."
        case .resyncRequired: return "Your cloud copy was reset. MonLume will refresh it."
        case .consentOutdated: return "The cloud sync terms have changed. Update MonLume to continue."
        case .wipeInProgress: return "Your cloud copy is still being deleted. Try again shortly."
        case .exportExpired: return "That export expired. Request a new one."
        case .rateLimited: return "Too many requests. Wait a moment and try again."
        case .server, .unexpectedStatus, .transport: return "The server had a problem. Try again later."
        case .malformedResponse, .responseTooLarge: return "The server's answer couldn't be read."
        case .unsupportedSchema: return "This version of MonLume can't read the server's answer. Update the app."
        case .invalidRequest: return "The request wasn't valid."
        }
    }

    var isOffline: Bool { self == .offline }
}
