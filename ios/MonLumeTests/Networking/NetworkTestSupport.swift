import XCTest
@testable import MonLume

/// Scripted transport: each call pops the next step. Records every request it receives.
final class MockTransport: HTTPTransport {
    enum Step {
        case response(status: Int, body: Data, headers: [String: String])
        case failure(Error)
        case suspend                     // never answers until cancelled
    }
    private let lock = NSLock()
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let step = steps.isEmpty ? nil : steps.removeFirst()
        lock.unlock()
        guard let step else { throw URLError(.badServerResponse) }
        switch step {
        case .failure(let e): throw e
        case .suspend:
            try await Task.sleep(nanoseconds: 60 * 1_000_000_000)      // throws CancellationError when cancelled
            throw URLError(.timedOut)
        case .response(let status, let body, let headers):
            var h = headers
            if h["Content-Type"] == nil { h["Content-Type"] = "application/json; charset=utf-8" }
            let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: h)!
            return (body, http)
        }
    }

    static func json(_ status: Int = 200, _ text: String, headers: [String: String] = [:]) -> Step {
        .response(status: status, body: Data(text.utf8), headers: headers)
    }
}

struct Ping: Codable, Equatable { var status: String }

enum NetTest {
    static let base = URL(string: "https://api.example.test")!
    static func config(_ kind: APIEnvironmentKind = .production) -> APIConfiguration {
        APIConfiguration(kind: kind, baseURL: base)
    }
    static func pingEndpoint(auth: Bool = true) -> Endpoint<Ping> {
        Endpoint<Ping>(method: .get, path: "/v1/ping", requiresAuthentication: auth)
    }
    /// A client whose sleeps are recorded instead of waited for.
    static func client(_ transport: HTTPTransport, auth: AuthenticationProvider = NoAuthentication(),
                       retry: RetryPolicy = .standard, config: APIConfiguration = NetTest.config(),
                       sleeps: SleepLog = SleepLog()) -> DefaultAPIClient {
        DefaultAPIClient(configuration: config, transport: transport, authentication: auth, retry: retry,
                         sleep: { sleeps.record($0) }, jitter: { 1.0 })
    }
}

final class SleepLog {
    private let lock = NSLock()
    private(set) var values: [TimeInterval] = []
    func record(_ v: TimeInterval) { lock.lock(); values.append(v); lock.unlock() }
}

final class FakeTokenSource: TokenSource {
    var token: String?
    var refreshedToken: String?
    private(set) var refreshCalls = 0
    init(token: String?, refreshedToken: String? = nil) { self.token = token; self.refreshedToken = refreshedToken }
    func accessToken() async -> String? { token }
    func refresh() async -> Bool {
        refreshCalls += 1
        guard let r = refreshedToken else { return false }
        token = r; return true
    }
}
