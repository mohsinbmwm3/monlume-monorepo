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

    init(identity: Identity?) { self.identity = identity }

    func authenticate(_ request: URLRequest) async throws -> URLRequest {
        var r = request
        if let identity { r.setValue(identity.rawValue, forHTTPHeaderField: "x-local-identity") }
        return r
    }

    func refreshAfterUnauthorized() async -> Bool { false }
}
#endif
