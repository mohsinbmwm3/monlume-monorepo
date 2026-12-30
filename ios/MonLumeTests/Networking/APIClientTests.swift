import XCTest
@testable import MonLume

final class APIClientTests: XCTestCase {
    let ok = MockTransport.json(200, #"{"status":"ok"}"#)

    // MARK: Success and request shape

    func testSuccessDecodesAndSendsJSONAcceptHeaderWithoutCookies() async throws {
        let t = MockTransport([ok])
        let r = try await NetTest.client(t).send(NetTest.pingEndpoint())
        XCTAssertEqual(r, Ping(status: "ok"))
        let req = t.requests[0]
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertFalse(req.httpShouldHandleCookies)
        XCTAssertEqual(req.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(req.url?.absoluteString, "https://api.example.test/v1/ping")
    }

    func testQueryItemsAreEncodedIntoTheURL() async throws {
        let t = MockTransport([ok])
        var e = NetTest.pingEndpoint(); e.query = [URLQueryItem(name: "from", value: "2026-12-01"), URLQueryItem(name: "to", value: "2026-12-31")]
        _ = try await NetTest.client(t).send(e)
        XCTAssertEqual(t.requests[0].url?.query, "from=2026-12-01&to=2026-12-31")
    }

    func testPathCannotEscapeTheHost() async {
        for bad in ["v1/ping", "/v1/../admin", "//evil.test/x", "/v1/ping?x=1"] {
            var e = NetTest.pingEndpoint(); e = Endpoint<Ping>(method: .get, path: bad)
            do { _ = try await NetTest.client(MockTransport([ok])).send(e); XCTFail("accepted \(bad)") }
            catch { XCTAssertEqual(error as? APIError, .invalidRequest("path"), bad) }
        }
    }

    // MARK: Response handling

    func testNonJSONAndWrongShapeAreMalformed() async {
        for step in [MockTransport.json(200, "<html>", headers: ["Content-Type": "text/html"]), MockTransport.json(200, "[]"), MockTransport.json(200, #"{"nope":1}"#)] {
            do { _ = try await NetTest.client(MockTransport([step])).send(NetTest.pingEndpoint()); XCTFail() }
            catch { XCTAssertEqual(error as? APIError, .malformedResponse) }
        }
    }

    func testOversizedResponseIsRejected() async {
        var cfg = NetTest.config(); cfg.maxResponseBytes = 10
        do { _ = try await NetTest.client(MockTransport([ok]), config: cfg).send(NetTest.pingEndpoint()); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .responseTooLarge) }
    }

    func testValidateHookRejectsUnsupportedSchema() async {
        var e = NetTest.pingEndpoint(); e.validate = { _ in throw APIError.unsupportedSchema(9) }
        do { _ = try await NetTest.client(MockTransport([ok])).send(e); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .unsupportedSchema(9)) }
    }

    func testErrorStatusesMapToTypedErrors() async {
        let cases: [(Int, String, APIError)] = [
            (401, #"{"error":{"code":"UNAUTHENTICATED","message":"x","requestId":"r"}}"#, .unauthenticated),
            (403, #"{"error":{"code":"SYNC_NOT_ENABLED","message":"x","requestId":"r"}}"#, .forbidden(.syncNotEnabled)),
            (403, #"{"error":{"code":"INSUFFICIENT_SCOPE","message":"x","requestId":"r"}}"#, .forbidden(.insufficientScope)),
            (403, #"{"error":{"code":"REAUTH_REQUIRED","message":"x","requestId":"r"}}"#, .forbidden(.reauthRequired)),
            (403, #"{"error":{"code":"ACCOUNT_FROZEN","message":"x","requestId":"r"}}"#, .forbidden(.accountFrozen)),
            (403, "not json", .forbidden(.other)),
            (400, #"{"error":{"code":"VALIDATION_FAILED","message":"x","requestId":"r","issues":[{"path":"from","code":"invalid_type"}]}}"#,
                .validation([APIError.Issue(path: "from", code: "invalid_type")])),
            (404, "{}", .notFound),
            (501, "{}", .notImplemented),
            (418, "{}", .unexpectedStatus(418)),
        ]
        for (status, body, expected) in cases {
            do { _ = try await NetTest.client(MockTransport([MockTransport.json(status, body)]), retry: .none).send(NetTest.pingEndpoint(auth: false)); XCTFail("\(status)") }
            catch { XCTAssertEqual(error as? APIError, expected, "\(status) \(body)") }
        }
    }

    func testServerMessageIsNeverExposed() async {
        let body = #"{"error":{"code":"INTERNAL","message":"SECRET-DETAIL","requestId":"abc"}}"#
        do { _ = try await NetTest.client(MockTransport([MockTransport.json(500, body)]), retry: .none).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch {
            let api = error as? APIError
            XCTAssertEqual(api, .server(status: 500, code: "INTERNAL", requestID: "abc"))
            XCTAssertFalse(api!.userMessage.contains("SECRET-DETAIL"))
        }
    }

    // MARK: Retries

    func testRetriesTransientServerErrorsThenSucceeds() async throws {
        let t = MockTransport([MockTransport.json(503, "{}"), MockTransport.json(502, "{}"), ok])
        let sleeps = SleepLog()
        let r = try await NetTest.client(t, sleeps: sleeps).send(NetTest.pingEndpoint(auth: false))
        XCTAssertEqual(r.status, "ok"); XCTAssertEqual(t.callCount, 3)
        XCTAssertEqual(sleeps.values, [0.4, 0.8])                              // exponential, jitter fixed at 1.0
    }

    func testRetryIsBounded() async {
        let t = MockTransport(Array(repeating: MockTransport.json(503, "{}"), count: 10))
        do { _ = try await NetTest.client(t).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch { XCTAssertEqual(t.callCount, 3) }                               // first try plus two retries
    }

    func testClientErrorsAndOfflineAreNotRetried() async {
        for step in [MockTransport.json(400, "{}"), MockTransport.json(403, "{}"), MockTransport.json(404, "{}"), MockTransport.Step.failure(URLError(.notConnectedToInternet))] {
            let t = MockTransport([step, ok])
            _ = try? await NetTest.client(t).send(NetTest.pingEndpoint(auth: false))
            XCTAssertEqual(t.callCount, 1)
        }
    }

    func testTimeoutIsRetriedThenReported() async {
        let t = MockTransport(Array(repeating: MockTransport.Step.failure(URLError(.timedOut)), count: 5))
        do { _ = try await NetTest.client(t).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .timedOut); XCTAssertEqual(t.callCount, 3) }
    }

    func testOfflineMapsToOffline() async {
        let t = MockTransport([.failure(URLError(.notConnectedToInternet))])
        do { _ = try await NetTest.client(t).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .offline) }
    }

    func testRetryAfterIsHonouredWhenShortAndSurfacedWhenLong() async throws {
        let sleeps = SleepLog()
        let t = MockTransport([MockTransport.json(429, "{}", headers: ["Retry-After": "2"]), ok])
        _ = try await NetTest.client(t, sleeps: sleeps).send(NetTest.pingEndpoint(auth: false))
        XCTAssertEqual(sleeps.values, [2])

        let t2 = MockTransport([MockTransport.json(429, "{}", headers: ["Retry-After": "120"]), ok])
        do { _ = try await NetTest.client(t2).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .rateLimited(retryAfter: 120)); XCTAssertEqual(t2.callCount, 1) }
    }

    func testBackoffDelaysAreCappedAndJittered() {
        let p = RetryPolicy()
        XCTAssertEqual(p.delay(forAttempt: 0, jitter: 1), 0.4, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: 10, jitter: 1), 4, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: 1, jitter: 0), 0.4, accuracy: 1e-9)  // jitter floor 0.5 × 0.8
    }

    // MARK: Cancellation

    func testCancellationStopsTheRequestPromptly() async {
        let t = MockTransport([.suspend])
        let client = NetTest.client(t)
        let task = Task { try await client.send(NetTest.pingEndpoint(auth: false)) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("should have been cancelled") }
        catch { XCTAssertEqual(error as? APIError, .cancelled) }
    }

    func testAlreadyCancelledTaskNeverReachesTheNetwork() async {
        let t = MockTransport([ok])
        let client = NetTest.client(t)
        let task = Task { () -> Ping in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.send(NetTest.pingEndpoint(auth: false))
        }
        do { _ = try await task.value; XCTFail() } catch { XCTAssertEqual(error as? APIError, .cancelled) }
        XCTAssertEqual(t.callCount, 0)
    }

    // MARK: Authentication

    func testBearerTokenGoesInTheHeaderOnlyAndPublicEndpointsSendNone() async throws {
        let src = FakeTokenSource(token: "abc.def.ghi")
        let t = MockTransport([ok, ok])
        let client = NetTest.client(t, auth: BearerTokenAuthentication(source: src))
        _ = try await client.send(NetTest.pingEndpoint())
        _ = try await client.send(NetTest.pingEndpoint(auth: false))
        XCTAssertEqual(t.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer abc.def.ghi")
        XCTAssertFalse(t.requests[0].url!.absoluteString.contains("abc.def.ghi"))
        XCTAssertNil(t.requests[1].value(forHTTPHeaderField: "Authorization"))
    }

    func testSignedOutFailsBeforeSending() async {
        let t = MockTransport([ok])
        do { _ = try await NetTest.client(t, auth: BearerTokenAuthentication(source: FakeTokenSource(token: nil))).send(NetTest.pingEndpoint()); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .unauthenticated); XCTAssertEqual(t.callCount, 0) }
    }

    func testMalformedTokensAreRejected() {
        for bad in ["", "has space", "line\nbreak", "tab\there", String(repeating: "a", count: 5000), "ünïcode"] {
            XCTAssertFalse(BearerTokenAuthentication.isWellFormed(bad), bad)
        }
        XCTAssertTrue(BearerTokenAuthentication.isWellFormed("eyJhbGciOi.abc-DEF_123.sig"))
    }

    func testOneRefreshThenOneRetryAfter401() async throws {
        let src = FakeTokenSource(token: "old", refreshedToken: "new")
        let t = MockTransport([MockTransport.json(401, "{}"), ok])
        let r = try await NetTest.client(t, auth: BearerTokenAuthentication(source: src)).send(NetTest.pingEndpoint())
        XCTAssertEqual(r.status, "ok"); XCTAssertEqual(src.refreshCalls, 1)
        XCTAssertEqual(t.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer old")
        XCTAssertEqual(t.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer new")
    }

    func testSecond401SurfacesInsteadOfLooping() async {
        let src = FakeTokenSource(token: "old", refreshedToken: "new")
        let t = MockTransport([MockTransport.json(401, "{}"), MockTransport.json(401, "{}"), ok])
        do { _ = try await NetTest.client(t, auth: BearerTokenAuthentication(source: src)).send(NetTest.pingEndpoint()); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .unauthenticated); XCTAssertEqual(t.callCount, 2); XCTAssertEqual(src.refreshCalls, 1) }
    }

    func testFailedRefreshSurfaces401() async {
        let src = FakeTokenSource(token: "old", refreshedToken: nil)
        let t = MockTransport([MockTransport.json(401, "{}"), ok])
        do { _ = try await NetTest.client(t, auth: BearerTokenAuthentication(source: src)).send(NetTest.pingEndpoint()); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .unauthenticated); XCTAssertEqual(t.callCount, 1) }
    }
}

final class APIConfigurationTests: XCTestCase {
    func u(_ s: String) -> URL { URL(string: s)! }

    func testProductionAndDevelopmentRequireHTTPS() throws {
        for kind in [APIEnvironmentKind.production, .development] {
            XCTAssertThrowsError(try APIConfiguration.make(kind: kind, baseURL: u("http://api.example.test"), isDebugBuild: true)) { XCTAssertEqual($0 as? APIConfigurationError, .insecureTransport) }
            XCTAssertThrowsError(try APIConfiguration.make(kind: kind, baseURL: u("http://127.0.0.1:8787"), isDebugBuild: true)) { XCTAssertEqual($0 as? APIConfigurationError, .insecureTransport) }
            XCTAssertNoThrow(try APIConfiguration.make(kind: kind, baseURL: u("https://api.example.test"), isDebugBuild: false))
        }
    }

    func testLocalIsDebugOnlyAndLoopbackOnly() throws {
        XCTAssertNoThrow(try APIConfiguration.make(kind: .local, baseURL: u("http://127.0.0.1:8787"), isDebugBuild: true))
        XCTAssertNoThrow(try APIConfiguration.make(kind: .local, baseURL: u("http://localhost:8787"), isDebugBuild: true))
        XCTAssertThrowsError(try APIConfiguration.make(kind: .local, baseURL: u("http://127.0.0.1:8787"), isDebugBuild: false)) { XCTAssertEqual($0 as? APIConfigurationError, .environmentNotAllowed) }
        XCTAssertThrowsError(try APIConfiguration.make(kind: .local, baseURL: u("http://192.168.1.20:8787"), isDebugBuild: true)) { XCTAssertEqual($0 as? APIConfigurationError, .insecureTransport) }
        XCTAssertThrowsError(try APIConfiguration.make(kind: .local, baseURL: u("http://api.example.test"), isDebugBuild: true)) { XCTAssertEqual($0 as? APIConfigurationError, .insecureTransport) }
    }

    func testMalformedURLsAndMissingConfigurationAreRejected() {
        XCTAssertThrowsError(try APIConfiguration.make(kind: .production, baseURL: nil)) { XCTAssertEqual($0 as? APIConfigurationError, .notConfigured) }
        for bad in ["https://user:pw@api.example.test", "https://api.example.test?x=1", "https://api.example.test#f", "ftp://api.example.test"] {
            XCTAssertThrowsError(try APIConfiguration.make(kind: .production, baseURL: u(bad), isDebugBuild: false), bad)
        }
    }

    func testDevelopmentAndProductionAreNotConfiguredYet() {
        XCTAssertThrowsError(try APIEnvironments.configuration(for: .development)) { XCTAssertEqual($0 as? APIConfigurationError, .notConfigured) }
        XCTAssertThrowsError(try APIEnvironments.configuration(for: .production)) { XCTAssertEqual($0 as? APIConfigurationError, .notConfigured) }
    }

    func testInsecureFinalURLIsRefusedForNonLocalEnvironments() async {
        let cfg = APIConfiguration(kind: .production, baseURL: URL(string: "http://api.example.test")!)   // bypasses make()
        do { _ = try await NetTest.client(MockTransport([]), config: cfg).send(NetTest.pingEndpoint(auth: false)); XCTFail() }
        catch { XCTAssertEqual(error as? APIError, .insecureEndpoint) }
    }
}

final class RefreshTokenStoreTests: XCTestCase {
    func testKeychainStoreAddsThenUpdatesAndDeletes() throws {
        let kc = InMemoryKeychain()
        let store = KeychainRefreshTokenStore(keychain: kc, account: "t")
        XCTAssertNil(try store.loadRefreshToken())
        try store.saveRefreshToken("r1"); XCTAssertEqual(try store.loadRefreshToken(), "r1")
        try store.saveRefreshToken("r2"); XCTAssertEqual(try store.loadRefreshToken(), "r2")   // rotation replaces it
        try store.deleteRefreshToken(); XCTAssertNil(try store.loadRefreshToken())
    }
    func testKeychainFailureIsNotTreatedAsSignedOut() {
        let kc = InMemoryKeychain(); kc.failNextRead = .interactionNotAllowed
        XCTAssertThrowsError(try KeychainRefreshTokenStore(keychain: kc, account: "t").loadRefreshToken())
    }
}
