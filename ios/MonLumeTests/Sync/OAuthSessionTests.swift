import XCTest
@testable import MonLume

/// The token lifecycle against test adapters. Cognito itself has never been exercised.
final class OAuthSessionTests: XCTestCase {
    final class Browser: AuthorizationSessionRunner {
        var urls: [URL] = [], ephemeral: [Bool] = []
        var answer: (([String: String]) -> String)?          // query → callback URL
        func run(url: URL, callbackScheme: String, ephemeral e: Bool) async throws -> URL {
            urls.append(url); ephemeral.append(e)
            guard let answer else { throw OAuthError.cancelled }
            return URL(string: answer(OAuthSessionTests.query(url)))!
        }
    }
    final class Tokens: RefreshTokenStore {
        var token: String?
        func saveRefreshToken(_ t: String) throws { token = t }
        func loadRefreshToken() throws -> String? { token }
        func deleteRefreshToken() throws { token = nil }
    }
    final class Endpoint {
        var forms: [(path: String, form: [String: String])] = []
        var replies: [(Int, String)] = []
        var error: URLError?
        var gate: (() async -> Void)?
        func post(_ r: URLRequest) async throws -> (Data, Int) {
            var c = URLComponents(); c.percentEncodedQuery = String(data: r.httpBody ?? Data(), encoding: .utf8)
            forms.append((r.url!.lastPathComponent, Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })))
            await gate?()
            if let error { throw error }
            let (s, b) = replies.isEmpty ? (200, "{}") : replies.removeFirst()
            return (Data(b.utf8), s)
        }
    }
    static func query(_ u: URL) -> [String: String] { Dictionary(uniqueKeysWithValues: (URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) }
    static func jwt(_ n: String) -> String { "eyJhbGciOiJub25lIn0.\(n).c2ln" }
    static func reply(_ n: String, refresh: String? = nil, expires: Int = 600) -> (Int, String) {
        (200, #"{"access_token":"\#(jwt(n))","token_type":"Bearer","expires_in":\#(expires)\#(refresh.map { #","refresh_token":"\#($0)""# } ?? "")}"#)
    }

    let browser = Browser(), tokens = Tokens(), endpoint = Endpoint()
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let config = OAuthConfiguration(issuer: URL(string: "https://idp.example.test/pool")!, authorizationEndpoint: URL(string: "https://login.example.test/oauth2/authorize")!,
                                    tokenEndpoint: URL(string: "https://login.example.test/oauth2/token")!, revocationEndpoint: URL(string: "https://login.example.test/oauth2/revoke")!,
                                    clientID: "client", redirectURI: URL(string: "monlume://auth/callback")!)
    func session() -> OAuthSession { OAuthSession(config: config, runner: browser, store: tokens, post: endpoint.post, now: { self.clock }) }

    func testSignInUsesPKCEAndStoresOnlyTheRefreshToken() async throws {
        browser.answer = { "monlume://auth/callback?code=abc&state=\($0["state"]!)" }
        endpoint.replies = [Self.reply("one", refresh: "r1")]
        let s = session(); try await s.signIn()
        let q = Self.query(browser.urls[0]), f = endpoint.forms[0].form
        XCTAssertEqual(q["code_challenge_method"], "S256"); XCTAssertEqual(q["code_challenge"], PKCE.challenge(forVerifier: f["code_verifier"]!))
        XCTAssertEqual(f["grant_type"], "authorization_code"); XCTAssertEqual(f["code"], "abc"); XCTAssertNil(f["client_secret"])
        XCTAssertEqual(tokens.token, "r1"); XCTAssertEqual(browser.ephemeral, [true])     // no Safari cookies: switching accounts must ask who you are
        let t = try await s.accessToken(); XCTAssertEqual(t, Self.jwt("one")); XCTAssertEqual(endpoint.forms.count, 1)
    }

    func testTamperedOrForeignCallbacksAreRefusedBeforeAnyTokenRequest() async throws {
        let bad: [(String, OAuthError)] = [("monlume://auth/callback?code=abc&state=wrong", .stateMismatch), ("evil://auth/callback?code=abc", .redirectMismatch),
                                           ("monlume://auth/callback?error=access_denied&state=x", .providerError("access_denied"))]
        for (url, expected) in bad {
            browser.answer = { _ in url }
            await assertThrows(expected) { try await self.session().signIn() }
        }
        browser.answer = { "monlume://auth/callback?state=\($0["state"]!)" }
        await assertThrows(OAuthError.missingCode) { try await self.session().signIn() }
        browser.answer = nil
        await assertThrows(OAuthError.cancelled) { try await self.session().signIn() }
        XCTAssertTrue(endpoint.forms.isEmpty); XCTAssertNil(tokens.token)
    }

    func testRefreshRotatesOnceForConcurrentCallers() async throws {
        tokens.token = "r1"; endpoint.replies = [Self.reply("two", refresh: "r2")]
        let s = session()
        async let a = s.accessToken(); async let b = s.accessToken(); async let c = s.accessToken()
        let got = try await [a, b, c]
        XCTAssertEqual(got, Array(repeating: Self.jwt("two"), count: 3)); XCTAssertEqual(endpoint.forms.count, 1); XCTAssertEqual(tokens.token, "r2")
        clock += 541                                                     // inside the last minute of ten
        endpoint.replies = [Self.reply("three", refresh: "r3")]
        let next = try await s.accessToken()
        XCTAssertEqual(next, Self.jwt("three")); XCTAssertEqual(endpoint.forms.last?.form["refresh_token"], "r2")
    }

    func testARejectedRefreshTokenSignsOutButBeingOfflineDoesNot() async throws {
        tokens.token = "r1"; endpoint.error = URLError(.notConnectedToInternet)
        let s = session()
        await assertThrows(APIError.offline) { _ = try await s.accessToken() }
        XCTAssertEqual(tokens.token, "r1")
        endpoint.error = nil; endpoint.replies = [(400, #"{"error":"invalid_grant"}"#)]
        let t = try await s.accessToken()
        XCTAssertNil(t); XCTAssertNil(tokens.token)
    }

    func testSigningOutDuringARefreshStaysSignedOut() async throws {
        tokens.token = "r1"
        let s = session()
        var released: CheckedContinuation<Void, Never>?
        let started = expectation(description: "refresh started")
        endpoint.gate = { await withCheckedContinuation { released = $0; started.fulfill() } }
        endpoint.replies = [(200, "{}"), Self.reply("late", refresh: "late")]
        let pending = Task { try await s.accessToken() }
        await fulfillment(of: [started], timeout: 2)
        endpoint.gate = nil
        await s.signOut()                                                // consumes the first reply (revocation)
        released?.resume()
        let t = try await pending.value
        XCTAssertNil(t); XCTAssertNil(tokens.token); XCTAssertEqual(endpoint.forms.map(\.path), ["token", "revoke"])
    }

    func testStepUpForcesAFreshLoginAndIsNotPersisted() async throws {
        tokens.token = "main"
        browser.answer = { "monlume://auth/callback?code=abc&state=\($0["state"]!)" }
        endpoint.replies = [Self.reply("step", refresh: "step-refresh")]
        try await session().signIn(forceLogin: true, scopes: ["monlume/read", "monlume/export"])
        let q = Self.query(browser.urls[0])
        XCTAssertEqual(q["prompt"], "login"); XCTAssertEqual(q["scope"], "monlume/read monlume/export"); XCTAssertEqual(browser.ephemeral, [true]); XCTAssertEqual(tokens.token, "main")
    }

    func testEndingAStepUpReturnsToTheOrdinarySession() async throws {
        tokens.token = "main"
        browser.answer = { "monlume://auth/callback?code=abc&state=\($0["state"]!)" }
        endpoint.replies = [Self.reply("step", refresh: "step-refresh"), (200, "{}"), Self.reply("ordinary", refresh: "main-2")]
        let s = session()
        try await s.signIn(forceLogin: true, scopes: ["monlume/read", "monlume/export"])
        var t = try await s.accessToken(); XCTAssertEqual(t, Self.jwt("step"))
        await s.endStepUp()
        XCTAssertEqual(endpoint.forms.last?.path, "revoke"); XCTAssertEqual(endpoint.forms.last?.form["token"], "step-refresh"); XCTAssertEqual(tokens.token, "main")
        t = try await s.accessToken(); XCTAssertEqual(t, Self.jwt("ordinary")); XCTAssertEqual(tokens.token, "main-2")
        await s.endStepUp(); XCTAssertEqual(endpoint.forms.count, 3)      // nothing left to end
    }

    func testARotationThatFinishesDuringAStepUpIsNotLost() async throws {
        tokens.token = "main"; let s = session()
        var released: CheckedContinuation<Void, Never>?
        let started = expectation(description: "refresh started")
        endpoint.gate = { await withCheckedContinuation { released = $0; started.fulfill() } }
        browser.answer = { "monlume://auth/callback?code=abc&state=\($0["state"]!)" }
        endpoint.replies = [Self.reply("step"), Self.reply("late", refresh: "main-2")]
        let pending = Task { await s.refresh() }
        await fulfillment(of: [started], timeout: 2); endpoint.gate = nil
        try await s.signIn(forceLogin: true, scopes: ["monlume/read"])
        released?.resume(); _ = await pending.value
        XCTAssertEqual(tokens.token, "main-2"); let t = try await s.accessToken(); XCTAssertEqual(t, Self.jwt("step"))
    }

    func testConfigurationRefusesInsecureOrMixedEndpoints() {
        var c = config; c.tokenEndpoint = URL(string: "http://login.example.test/oauth2/token")!
        XCTAssertThrowsError(try c.validate())
        c = config; c.tokenEndpoint = URL(string: "https://other.example.test/oauth2/token")!
        XCTAssertThrowsError(try c.validate())
    }

    /// Debug builds point at the personal development pool, and only over HTTPS with the app's own redirect.
    func testTheDevelopmentPoolIsConfigured() throws {
        let c = try XCTUnwrap(OAuthEnvironment.configuration())
        XCTAssertEqual(c.issuer.absoluteString, "https://cognito-idp.us-east-1.amazonaws.com/us-east-1_Akhlxa3Ks")
        XCTAssertEqual(c.authorizationEndpoint.host, "monlume-dev-845346050401.auth.us-east-1.amazoncognito.com"); XCTAssertEqual(c.redirectURI.absoluteString, "monlume://auth/callback")
        XCTAssertFalse(c.scopes.contains { $0.contains("export") || $0.contains("delete") })     // sensitive scopes only in a step-up
    }
}
