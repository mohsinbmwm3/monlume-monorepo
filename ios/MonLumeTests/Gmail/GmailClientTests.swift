import XCTest
@testable import MonLume

final class GmailClientTests: XCTestCase {
    private let server = FakeGmail()
    private var slept: [TimeInterval] = []
    private func client(_ tokens: TokenSource = FakeTokenSource(token: "ya29.test")) -> GmailClient { GmailClient(transport: server, tokens: tokens, sleep: { self.slept.append($0) }) }
    private func mail(_ id: String) -> FakeGmail.Mail { .init(id: id, date: Date(), from: "x@hsbc.co.in", subject: "Statement", files: [("a.pdf", Data("%PDF".utf8))]) }
    private func rejects<T>(_ e: GmailError, _ f: () async throws -> T) async { do { _ = try await f(); XCTFail("expected \(e)") } catch { XCTAssertEqual(error as? GmailError, e) } }

    func testPagesUntilDoneOrTheLimit() async throws {
        server.mails = (0..<25).map { mail("m\($0)") }; server.pageSize = 10
        let all = try await client().search("x after:0", limit: 100)
        XCTAssertEqual(all.ids.count, 25); XCTAssertFalse(all.hasMore); XCTAssertEqual(server.requests.count, 3)
        let some = try await client().search("x after:0", limit: 15)
        XCTAssertEqual(some.ids.count, 15); XCTAssertTrue(some.hasMore)
    }

    func testNeverAsksForMessageTextAndSendsTheTokenOnlyInTheHeader() async throws {
        server.mails = [mail("m1")]
        let m = try await client().message("m1")
        XCTAssertEqual(m.attachments.map(\.filename), ["a.pdf"]); XCTAssertTrue(m.senderVerified)
        let fields = server.query(0)["fields"]!
        XCTAssertFalse(fields.contains("data")); XCTAssertFalse(fields.contains("snippet")); XCTAssertFalse(fields.contains("raw"))
        XCTAssertEqual(server.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer ya29.test"); XCTAssertFalse(server.requests[0].url!.absoluteString.contains("ya29"))
    }

    func testFindsAttachmentsInsideAForwardedMessageAndDecodesThem() async throws {
        var m = mail("m1"); m.nested = true; m.files = [("a.pdf", Data((0...255).map(UInt8.init)))]; server.mails = [m]
        let found = try await client().message("m1")
        let data = try await client().attachment(found.attachments[0], of: "m1", maxBytes: 1000)
        XCTAssertEqual(data, m.files[0].data)
        await rejects(.tooLarge) { try await client().attachment(found.attachments[0], of: "m1", maxBytes: 10) }
        XCTAssertEqual(server.downloads, 1)                       // the size was known, so it wasn't downloaded
    }

    func testAnExpiredTokenIsRefreshedOnceAndThenNeedsReconnecting() async throws {
        server.before = { r in r.value(forHTTPHeaderField: "Authorization") == "Bearer old" ? (401, "{}") : nil }
        let good = FakeTokenSource(token: "old", refreshedToken: "new")
        let address = try await client(good).address()
        XCTAssertEqual(address, "someone@example.test"); XCTAssertEqual(good.refreshCalls, 1)
        await rejects(.reconnect) { try await client(FakeTokenSource(token: "old")).address() }
        server.before = { _ in (401, "{}") }
        let refused = FakeTokenSource(token: "old", refreshedToken: "new")
        await rejects(.reconnect) { try await client(refused).address() }; XCTAssertEqual(refused.refreshCalls, 1)
        await rejects(.reconnect) { try await client(FakeTokenSource(token: nil)).address() }
    }

    func testWaitsWhenLimitedAndGivesUpInTheEnd() async throws {
        var n = 0
        server.before = { _ in n += 1; return n < 3 ? (n == 1 ? 429 : 403, #"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#) : nil }
        _ = try await client().address(); XCTAssertEqual(slept, [1, 2])
        server.before = { _ in (429, "{}") }; await rejects(.busy) { try await client().address() }
        server.before = { _ in (503, "") }; await rejects(.unavailable) { try await client().address() }
        server.before = { _ in (403, #"{"error":{"errors":[{"reason":"accessNotConfigured"}]}}"#) }; await rejects(.notEnabled) { try await client().address() }
        server.before = { _ in (403, #"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#) }; await rejects(.reconnect) { try await client().address() }
        server.before = { _ in throw URLError(.notConnectedToInternet) }; await rejects(.offline) { try await client().address() }
        server.before = { _ in (200, "<html>") }; await rejects(.unavailable) { try await client().address() }
    }

    func testAnIdCannotChangeTheAddressOfARequest() async {
        for id in ["", "../../other", "a/b", "a?x=1", "a%2Fb"] { await rejects(.unavailable) { try await client().message(id) } }
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: Google's sign-in

    private let google = GoogleOAuth.configuration(clientID: "123456-abcdef.apps.googleusercontent.com")!
    private func session(_ b: OAuthSessionTests.Browser, _ t: OAuthSessionTests.Tokens, _ e: OAuthSessionTests.Endpoint) -> OAuthSession { OAuthSession(config: google, runner: b, store: t, post: e.post) }
    private static func reply(_ scope: String) -> (Int, String) { (200, #"{"access_token":"ya29.a","refresh_token":"1//r","token_type":"Bearer","expires_in":3599,"scope":"\#(scope)"}"#) }

    func testAuthorizationAsksForReadOnlyMailAndNothingElse() async throws {
        let b = OAuthSessionTests.Browser(), t = OAuthSessionTests.Tokens(), e = OAuthSessionTests.Endpoint()
        b.answer = { "com.googleusercontent.apps.123456-abcdef:/oauth2redirect?code=c&state=\($0["state"]!)" }; e.replies = [Self.reply(GoogleOAuth.scope)]
        let s = session(b, t, e); try await s.signIn()
        let q = OAuthSessionTests.query(b.urls[0])
        XCTAssertEqual(b.urls[0].host, "accounts.google.com"); XCTAssertEqual(q["scope"], "https://www.googleapis.com/auth/gmail.readonly")
        XCTAssertEqual(q["code_challenge_method"], "S256"); XCTAssertEqual(q["redirect_uri"], "com.googleusercontent.apps.123456-abcdef:/oauth2redirect")
        XCTAssertNil(q["client_secret"]); XCTAssertNil(e.forms[0].form["client_secret"]); XCTAssertEqual(t.token, "1//r")
        e.replies = [(200, "{}")]
        let confirmed = await s.signOut()
        XCTAssertTrue(confirmed); XCTAssertNil(t.token); XCTAssertEqual(e.forms[1].path, "revoke"); XCTAssertEqual(e.forms[1].form, ["token": "1//r"])
    }

    func testAnUntickedPermissionIsNotASuccess() async throws {
        let b = OAuthSessionTests.Browser(), t = OAuthSessionTests.Tokens(), e = OAuthSessionTests.Endpoint()
        b.answer = { "com.googleusercontent.apps.123456-abcdef:/oauth2redirect?code=c&state=\($0["state"]!)" }; e.replies = [Self.reply("openid"), (200, "{}")]
        do { try await session(b, t, e).signIn(); XCTFail() } catch { XCTAssertEqual(error as? OAuthError, .scopeNotGranted) }
        XCTAssertNil(t.token); XCTAssertEqual(e.forms.last?.path, "revoke")
    }

    func testRevocationReportsWhenGoogleCannotBeReached() async {
        let t = OAuthSessionTests.Tokens(), e = OAuthSessionTests.Endpoint(); t.token = "1//r"; e.error = URLError(.notConnectedToInternet)
        let confirmed = await session(.init(), t, e).signOut()
        XCTAssertFalse(confirmed); XCTAssertNil(t.token)
    }

    func testOnlyAnIOSClientIdAndGooglesOwnHostsAreAccepted() {
        for bad in ["", "$(MONLUME_GOOGLE_CLIENT_ID)", "abc", "123-x.apps.googleusercontent.com.evil.test", "123-x.apps.googleusercontent.com/../"] { XCTAssertNil(GoogleOAuth.configuration(clientID: bad), bad) }
        var c = google; c.tokenEndpoint = URL(string: "https://evil.test/token")!; XCTAssertThrowsError(try c.validate())
        XCTAssertNotEqual(GoogleOAuth.keychainAccount, KeychainRefreshTokenStore().account)
    }
}
