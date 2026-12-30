import Foundation

/// Supplies credentials for a request. The client doesn't know how they were obtained.
protocol AuthenticationProvider {
    /// Returns the request with credentials applied. Throws `APIError.unauthenticated` when none are available.
    func authenticate(_ request: URLRequest) async throws -> URLRequest
    /// Called once after a 401. Return true if credentials changed (for example a refreshed access token), so the
    /// client may retry the request one time. Return false to surface the 401.
    func refreshAfterUnauthorized() async -> Bool
}

/// For public endpoints and for state where nobody is signed in.
struct NoAuthentication: AuthenticationProvider {
    func authenticate(_ request: URLRequest) async throws -> URLRequest { request }
    func refreshAfterUnauthorized() async -> Bool { false }
}
