#if DEBUG
import Foundation

/// DEBUG ONLY. The local mock backend identifies synthetic users by an `x-local-identity` header. A deployed backend
/// ignores it and a Release build doesn't contain this type: the whole file is compiled out, and
/// `tools/check_boundaries.sh` fails if the header name appears anywhere else.
final class LocalIdentityAuthentication: AuthenticationProvider {
    enum Identity: String, CaseIterable, Identifiable {
        case alice      // sync enabled, seeded fictional data
        case bob        // account exists, sync not enabled
        var id: String { rawValue }
    }

    /// nil sends no identity at all, which the mock answers with 401.
    var identity: Identity?

    /// A throwaway synthetic user ("e2e-…") for end-to-end tests, so each run gets its own empty account. Takes precedence over `identity`.
    private let syntheticUser: String?
    /// Pretend the last interactive sign-in was this many seconds ago (exercises REAUTH_REQUIRED).
    var signInAge: Int?

    init(identity: Identity?) { self.identity = identity; syntheticUser = nil }
    init(syntheticUser: String) { identity = nil; self.syntheticUser = syntheticUser }

    func authenticate(_ request: URLRequest) async throws -> URLRequest {
        var r = request
        if let who = syntheticUser ?? identity?.rawValue { r.setValue(who, forHTTPHeaderField: "x-local-identity") }
        if let signInAge { r.setValue(String(signInAge), forHTTPHeaderField: "x-local-auth-age") }
        return r
    }

    func refreshAfterUnauthorized() async -> Bool { false }
}
#endif
