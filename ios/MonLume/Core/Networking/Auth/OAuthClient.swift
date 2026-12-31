import Foundation
import Security

// Infrastructure-independent OAuth 2.0 Authorization Code + PKCE (S256) client for Amazon Cognito's hosted UI.
// Debug builds take the development pool from Config/Dev.xcconfig; Release builds have none. The real
// sign-in page opens from the app. A script has completed this flow against the pool, but this Swift code has not yet completed a real sign-in.

struct OAuthConfiguration: Equatable {
    var issuer: URL                       // https://cognito-idp.<region>.amazonaws.com/<pool-id>
    var authorizationEndpoint: URL        // https://<domain>.auth.<region>.amazoncognito.com/oauth2/authorize
    var tokenEndpoint: URL                // .../oauth2/token
    var revocationEndpoint: URL           // .../oauth2/revoke
    var clientID: String                  // public client: no secret
    var redirectURI: URL                  // exact match with the app client's callback, e.g. monlume://auth/callback
    var scopes: [String] = ["monlume/read", "monlume/write"]

    /// Cognito signs in to MonLume. Google only grants read access to mail; it is never an identity for MonLume.
    enum Provider { case cognito, google }
    var provider = Provider.cognito

    enum Invalid: Error, Equatable { case notHTTPS, badRedirect, emptyClient, hostMismatch }

    /// Rejects anything that isn't an https endpoint on one host, or a redirect that isn't a custom-scheme or https URL without query.
    func validate() throws {
        for u in [issuer, authorizationEndpoint, tokenEndpoint, revocationEndpoint] where u.scheme?.lowercased() != "https" { throw Invalid.notHTTPS }
        if provider == .google {                 // Google's endpoints are on separate, fixed hosts
            guard authorizationEndpoint.host == "accounts.google.com", tokenEndpoint.host == "oauth2.googleapis.com", revocationEndpoint.host == "oauth2.googleapis.com" else { throw Invalid.hostMismatch }
        } else {
            guard let host = authorizationEndpoint.host, !host.isEmpty, host == tokenEndpoint.host, host == revocationEndpoint.host,
                  issuer.host?.isEmpty == false, issuer.pathComponents.count > 1 else { throw Invalid.hostMismatch }
        }
        guard !clientID.isEmpty else { throw Invalid.emptyClient }
        guard let s = redirectURI.scheme, !s.isEmpty, redirectURI.query == nil, redirectURI.fragment == nil else { throw Invalid.badRedirect }
    }
}

/// Environment-driven source. Returns nil until the AWS development stack is approved and its values are supplied (Info.plist keys
/// or a build setting). Never read from the repository.
enum OAuthEnvironment {
    static func configuration(bundle: Bundle = .main) -> OAuthConfiguration? {
        func url(_ key: String) -> URL? { (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) } }
        guard let issuer = url("MonLumeOAuthIssuer"), let auth = url("MonLumeOAuthAuthorizeURL"), let token = url("MonLumeOAuthTokenURL"),
              let revoke = url("MonLumeOAuthRevokeURL"), let redirect = url("MonLumeOAuthRedirectURI"),
              let client = bundle.object(forInfoDictionaryKey: "MonLumeOAuthClientID") as? String, !client.isEmpty else { return nil }
        let c = OAuthConfiguration(issuer: issuer, authorizationEndpoint: auth, tokenEndpoint: token, revocationEndpoint: revoke, clientID: client, redirectURI: redirect)
        return (try? c.validate()) == nil ? nil : c
    }
}

enum PKCE {
    /// 32 random bytes, base64url without padding (43 characters, inside RFC 7636's 43...128).
    static func randomURLSafe(bytes: Int = 32) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        precondition(status == errSecSuccess, "secure random failed")
        return base64URL(Data(b))
    }
    static func challenge(forVerifier v: String) -> String { base64URL(Hashing.sha256(Data(v.utf8))) }
    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func isValidVerifier(_ v: String) -> Bool { (43...128).contains(v.count) && v.range(of: #"^[A-Za-z0-9\-._~]+$"#, options: .regularExpression) != nil }
}

/// One authorization attempt: fresh verifier, state and nonce that live only in memory and are single-use.
struct AuthorizationRequest: Equatable {
    let verifier: String, state: String, nonce: String
    let url: URL

    static func make(_ config: OAuthConfiguration, forceLogin: Bool = false, scopes: [String]? = nil) throws -> AuthorizationRequest {
        try config.validate()
        let verifier = PKCE.randomURLSafe(), state = PKCE.randomURLSafe(bytes: 24), nonce = PKCE.randomURLSafe(bytes: 24)
        var c = URLComponents(url: config.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        var q = [("response_type", "code"), ("client_id", config.clientID), ("redirect_uri", config.redirectURI.absoluteString),
                 ("scope", (scopes ?? config.scopes).joined(separator: " ")), ("state", state),
                 ("code_challenge", PKCE.challenge(forVerifier: verifier)), ("code_challenge_method", "S256")]
        switch config.provider {
        case .cognito: q.append(("nonce", nonce))
        case .google: q += [("access_type", "offline"), ("prompt", "select_account consent")]
        }
        if forceLogin { q.append(("prompt", "login")) }       // step-up: a fresh interactive sign-in for export/delete
        c.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) }
        return AuthorizationRequest(verifier: verifier, state: state, nonce: nonce, url: c.url!)
    }
}

enum OAuthError: Error, Equatable {
    case cancelled, stateMismatch, redirectMismatch, missingCode, providerError(String), invalidResponse, tokenRejected, notConfigured, scopeNotGranted
}

/// Validates the redirect the system browser hands back. Constant-time-ish compare is unnecessary (state is single-use, in memory).
enum CallbackValidator {
    static func code(from callback: URL, request: AuthorizationRequest, config: OAuthConfiguration) throws -> String {
        guard callback.scheme == config.redirectURI.scheme, callback.host == config.redirectURI.host, callback.path == config.redirectURI.path else { throw OAuthError.redirectMismatch }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let e = v("error") { throw OAuthError.providerError(e) }       // the error code only, never the description
        guard v("state") == request.state else { throw OAuthError.stateMismatch }
        guard let code = v("code"), !code.isEmpty else { throw OAuthError.missingCode }
        return code
    }
}

struct TokenResponse: Decodable, Equatable {
    var access_token: String
    var refresh_token: String?
    var id_token: String?
    var expires_in: Int
    var token_type: String
    var scope: String?
}

/// Runs the browser step. The system implementation uses ASWebAuthenticationSession; tests inject a fake.
protocol AuthorizationSessionRunner {
    func run(url: URL, callbackScheme: String, ephemeral: Bool) async throws -> URL
}

/// Performs the token exchange and refresh. Serialized: two concurrent callers share one refresh, because refresh tokens rotate and a
/// second use of the old one would sign the user out.
actor OAuthSession: TokenSource {
    private let config: OAuthConfiguration
    private let runner: AuthorizationSessionRunner?
    private let store: RefreshTokenStore
    private let post: (URLRequest) async throws -> (Data, Int)
    private var accessToken_: String?
    private var expiry: Date?
    private var refreshTask: Task<Bool, Never>?
    private var transportFailure: APIError?          // why the last refresh couldn't reach the server, if it couldn't
    private var session = 0                          // changes on sign-in and sign-out, so a late refresh can't restore an old session
    private var isStepUp = false                     // the access token in memory came from a step-up sign-in
    private var stepUpRefresh: String?               // never stored; kept only so it can be revoked
    private let now: () -> Date

    init(config: OAuthConfiguration, runner: AuthorizationSessionRunner?, store: RefreshTokenStore,
         post: @escaping (URLRequest) async throws -> (Data, Int) = OAuthSession.urlSessionPost, now: @escaping () -> Date = Date.init) {
        self.config = config; self.runner = runner; self.store = store; self.post = post; self.now = now
    }

    /// Interactive sign-in. Never shares cookies with Safari: otherwise "Use a different account" would silently sign the previous
    /// account back in. `forceLogin` and a narrower `scopes` give the short-lived step-up session for export or deletion.
    func signIn(forceLogin: Bool = false, scopes: [String]? = nil) async throws {
        guard let runner else { throw OAuthError.notConfigured }
        let req = try AuthorizationRequest.make(config, forceLogin: forceLogin, scopes: scopes)
        let callback: URL
        do { callback = try await runner.run(url: req.url, callbackScheme: config.redirectURI.scheme ?? "", ephemeral: true) }
        catch { throw OAuthError.cancelled }
        let code = try CallbackValidator.code(from: callback, request: req, config: config)
        let tokens = try await tokenRequest(["grant_type": "authorization_code", "client_id": config.clientID, "code": code,
                                              "redirect_uri": config.redirectURI.absoluteString, "code_verifier": req.verifier])
        // Google lets people untick a permission and still finish.
        if config.provider == .google, !Set(scopes ?? config.scopes).isSubset(of: Set((tokens.scope ?? "").split(separator: " ").map(String.init))) {
            _ = await revoke(tokens.refresh_token ?? tokens.access_token)
            throw OAuthError.scopeNotGranted
        }
        session += 1
        try accept(tokens, persistRefresh: !forceLogin)           // a step-up session is never persisted
        isStepUp = forceLogin; stepUpRefresh = forceLogin ? tokens.refresh_token : nil
    }

    /// Drops the step-up session as soon as the sensitive request is done. Its token has only that request's scopes, and it may even belong to
    /// a different account. The next request refreshes the ordinary session.
    func endStepUp() async {
        guard isStepUp else { return }
        let r = stepUpRefresh
        isStepUp = false; stepUpRefresh = nil; accessToken_ = nil; expiry = nil
        if let r { _ = await revoke(r) }
    }

    private func revoke(_ token: String) async -> Bool {
        let form = config.provider == .google ? ["token": token] : ["token": token, "client_id": config.clientID]
        return (try? await tokenRequestRaw(config.revocationEndpoint, form))?.1 == 200
    }

    func accessToken() async throws -> String? {
        if let t = accessToken_, let e = expiry, e.timeIntervalSince(now()) > 60 { return t }
        if await refresh() { return accessToken_ }                 // refresh about a minute before the 10-minute expiry
        if let f = transportFailure { throw f }
        return nil
    }

    func refresh() async -> Bool {
        if let running = refreshTask { return await running.value }     // serialize: one rotation at a time
        let task = Task<Bool, Never> { [self] in await self.performRefresh() }
        refreshTask = task
        let ok = await task.value
        refreshTask = nil
        return ok
    }

    private func performRefresh() async -> Bool {
        transportFailure = nil
        guard let refresh = try? store.loadRefreshToken() else { return false }
        let mine = session
        do {
            let t = try await tokenRequest(["grant_type": "refresh_token", "client_id": config.clientID, "refresh_token": refresh])
            guard mine == session else {                           // signed out (or in again) while waiting: drop the late answer
                // A step-up doesn't replace the stored session, so its rotated token must still be kept or the next refresh would sign out.
                if (try? store.loadRefreshToken()) == refresh, let r = t.refresh_token { try? store.saveRefreshToken(r) }
                return false
            }
            try accept(t, persistRefresh: true)                    // the rotated refresh token is saved BEFORE the new access token is used
            return true
        } catch {
            guard mine == session else { return false }
            accessToken_ = nil; expiry = nil
            if let u = error as? URLError { transportFailure = DefaultAPIClient.map(u) }
            if case OAuthError.tokenRejected = error { try? store.deleteRefreshToken() }   // revoked or already rotated: sign out locally, keep local data
            return false
        }
    }

    /// Forgets the session on this device first, then asks the server to revoke it (best effort: being offline can't keep someone signed in).
    /// Returns whether the server confirmed it.
    @discardableResult
    func signOut() async -> Bool {
        let r = try? store.loadRefreshToken()
        session += 1
        try? store.deleteRefreshToken()
        await endStepUp()
        accessToken_ = nil; expiry = nil
        guard let r else { return true }
        return await revoke(r)
    }

    private func accept(_ t: TokenResponse, persistRefresh: Bool) throws {
        guard t.token_type.lowercased() == "bearer", BearerTokenAuthentication.isWellFormed(t.access_token), t.expires_in > 0 else { throw OAuthError.invalidResponse }
        if persistRefresh, let r = t.refresh_token { try store.saveRefreshToken(r) }
        accessToken_ = t.access_token; expiry = now().addingTimeInterval(TimeInterval(t.expires_in))
    }

    private func tokenRequest(_ form: [String: String]) async throws -> TokenResponse {
        let (data, status) = try await tokenRequestRaw(config.tokenEndpoint, form)
        guard status == 200 else { throw (status == 400 || status == 401) ? OAuthError.tokenRejected : OAuthError.invalidResponse }
        guard let t = try? JSONDecoder().decode(TokenResponse.self, from: data) else { throw OAuthError.invalidResponse }
        return t
    }
    private func tokenRequestRaw(_ url: URL, _ form: [String: String]) async throws -> (Data, Int) {
        var r = URLRequest(url: url); r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        r.httpBody = Data(form.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        return try await post(r)
    }

    static func urlSessionPost(_ r: URLRequest) async throws -> (Data, Int) {
        let c = URLSessionConfiguration.ephemeral; c.urlCache = nil; c.httpCookieStorage = nil; c.timeoutIntervalForRequest = 15
        let (d, resp) = try await URLSession(configuration: c).data(for: r)
        return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
