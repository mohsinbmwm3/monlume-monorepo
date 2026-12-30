import Foundation

/// Supplies and refreshes an OAuth 2.0 access token. The Cognito PKCE implementation is a later milestone; nothing
/// in this milestone starts a live sign-in.
protocol TokenSource {
    /// A currently valid access token, or nil when signed out. Throws a transport error when the token needs refreshing but the
    /// server can't be reached: being offline is not the same as being signed out.
    func accessToken() async throws -> String?
    /// Exchanges the refresh token for a new access token. Returns false when signed out or the refresh was refused.
    /// Refresh tokens rotate, so an implementation must persist the new one before returning true.
    func refresh() async -> Bool
}

/// Sends `Authorization: Bearer <access token>`. The token is only ever put in this header: never in a URL, log or body.
struct BearerTokenAuthentication: AuthenticationProvider {
    let source: TokenSource

    func authenticate(_ request: URLRequest) async throws -> URLRequest {
        guard let token = try await source.accessToken(), Self.isWellFormed(token) else { throw APIError.unauthenticated }
        var r = request
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return r
    }

    func refreshAfterUnauthorized() async -> Bool { await source.refresh() }

    /// Rejects empty tokens and anything that could break out of a header value.
    static func isWellFormed(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 4096 else { return false }
        return token.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F }
    }
}

/// Persists the refresh token. The access token is deliberately not stored here: it lives in memory only.
protocol RefreshTokenStore {
    func loadRefreshToken() throws -> String?
    func saveRefreshToken(_ token: String) throws
    func deleteRefreshToken() throws
}

/// Keychain-backed refresh token storage: this-device-only, not synchronized, readable after first unlock so a
/// background refresh can work. Nothing calls it in this milestone.
struct KeychainRefreshTokenStore: RefreshTokenStore {
    var keychain: KeychainStoring = SystemKeychainStore(service: "app.monlume.auth")
    var account = "refresh-token"

    func loadRefreshToken() throws -> String? {
        do {
            let data = try keychain.read(account: account, context: nil)
            return String(data: data, encoding: .utf8)
        } catch KeychainError.notFound { return nil }
    }

    func saveRefreshToken(_ token: String) throws {
        let data = Data(token.utf8)
        do { try keychain.add(data, account: account, protection: .afterFirstUnlockDeviceOnly) }
        catch KeychainError.duplicate { try keychain.update(data, account: account) }
    }

    func deleteRefreshToken() throws { try keychain.delete(account: account) }
}

/// Test and preview double.
final class InMemoryRefreshTokenStore: RefreshTokenStore {
    private var token: String?
    func loadRefreshToken() throws -> String? { token }
    func saveRefreshToken(_ token: String) throws { self.token = token }
    func deleteRefreshToken() throws { token = nil }
}
