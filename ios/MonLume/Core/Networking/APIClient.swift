import Foundation
import os

/// What the rest of the app depends on. Features and repositories take this protocol, never URLSession.
protocol APIClient {
    func send<Response: Decodable>(_ endpoint: Endpoint<Response>) async throws -> Response
}

/// Bounded retries for transient failures of idempotent (GET) requests only.
struct RetryPolicy: Equatable {
    var maxRetries = 2
    var baseDelay: TimeInterval = 0.4
    var maxDelay: TimeInterval = 4
    static let standard = RetryPolicy()
    static let none = RetryPolicy(maxRetries: 0)

    /// Exponential backoff capped at `maxDelay`, scaled by a jitter factor in 0.5...1.0.
    func delay(forAttempt attempt: Int, jitter: Double) -> TimeInterval {
        let raw = min(maxDelay, baseDelay * pow(2, Double(attempt)))
        return raw * min(1, max(0.5, jitter))
    }
}

final class DefaultAPIClient: APIClient {
    typealias Sleeper = (TimeInterval) async throws -> Void

    private let configuration: APIConfiguration
    private let transport: HTTPTransport
    private let authentication: AuthenticationProvider
    private let retry: RetryPolicy
    private let sleep: Sleeper
    private let jitter: () -> Double
    private let log = Logger(subsystem: "app.monlume", category: "network")

    init(configuration: APIConfiguration,
         transport: HTTPTransport,
         authentication: AuthenticationProvider,
         retry: RetryPolicy = .standard,
         sleep: @escaping Sleeper = { seconds in try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) },
         jitter: @escaping () -> Double = { Double.random(in: 0.5...1.0) }) {
        self.configuration = configuration
        self.transport = transport
        self.authentication = authentication
        self.retry = retry
        self.sleep = sleep
        self.jitter = jitter
    }

    func send<Response: Decodable>(_ endpoint: Endpoint<Response>) async throws -> Response {
        let base = try buildRequest(endpoint)
        var attempt = 0
        var refreshed = false

        while true {
            try checkCancelled()
            do {
                var request = base
                if endpoint.requiresAuthentication { request = try await authentication.authenticate(request) }
                let (data, http) = try await perform(request)
                return try handle(data: data, response: http, endpoint: endpoint)
            } catch {
                let failure = Self.classify(error)
                if failure == .cancelled { throw APIError.cancelled }

                // One refresh-and-retry after a 401, then give up.
                if failure == .unauthenticated, endpoint.requiresAuthentication, !refreshed {
                    refreshed = true
                    if await authentication.refreshAfterUnauthorized() { continue }
                }

                guard endpoint.canRetry, attempt < retry.maxRetries, let wait = retryDelay(for: failure, attempt: attempt) else { throw failure }
                attempt += 1
                log.debug("retrying \(endpoint.path, privacy: .public) after transient failure (attempt \(attempt))")
                do { try await sleep(wait) } catch { throw APIError.cancelled }
            }
        }
    }

    // MARK: Request

    private func buildRequest<Response: Decodable>(_ endpoint: Endpoint<Response>) throws -> URLRequest {
        let url = try configuration.url(path: endpoint.path, query: endpoint.query)
        // Defence in depth: the final URL must still satisfy the transport rules for this environment.
        if url.scheme?.lowercased() != "https", configuration.kind != .local { throw APIError.insecureEndpoint }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: endpoint.timeout ?? configuration.requestTimeout)
        request.httpMethod = endpoint.method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = endpoint.body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.httpShouldHandleCookies = false
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { return try await transport.send(request) }
        catch is CancellationError { throw APIError.cancelled }
        catch let error as URLError { throw Self.map(error) }
        catch { throw error }
    }

    // MARK: Response

    private func handle<Response: Decodable>(data: Data, response: HTTPURLResponse, endpoint: Endpoint<Response>) throws -> Response {
        guard data.count <= configuration.maxResponseBytes else { throw APIError.responseTooLarge }
        let status = response.statusCode
        if (200..<300).contains(status) {
            guard endpoint.successStatuses.contains(status), Self.isJSON(response) else { throw APIError.malformedResponse }
            let value: Response
            do { value = try JSONDecoder().decode(Response.self, from: data) }
            catch { throw APIError.malformedResponse }
            try endpoint.validate(value)
            return value
        }
        let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
        throw Self.error(status: status, envelope: envelope?.error, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }

    private static func isJSON(_ response: HTTPURLResponse) -> Bool {
        (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("application/json")
    }

    /// Minimal error envelope. Kept private to the transport layer: callers see `APIError`, never server text.
    struct ErrorEnvelope: Decodable {
        struct Body: Decodable {
            struct Issue: Decodable { var path: String?; var code: String? }
            var code: String?
            var requestId: String?
            var issues: [Issue]?
        }
        var error: Body
    }

    static func error(status: Int, envelope: ErrorEnvelope.Body?, retryAfter: String?) -> APIError {
        let code = envelope?.code
        switch status {
        case 400:
            if code == "CONSENT_VERSION_MISMATCH" { return .consentOutdated }
            if code == "INVALID_CURSOR" { return .resyncRequired }        // e.g. the server's cursor key rotated: rebuild from a snapshot
            let issues = (envelope?.issues ?? []).map { APIError.Issue(path: $0.path ?? "", code: $0.code ?? "") }
            return .validation(issues)
        case 401: return .unauthenticated
        case 403:
            switch code {
            case "SYNC_NOT_ENABLED": return .forbidden(.syncNotEnabled)
            case "INSUFFICIENT_SCOPE": return .forbidden(.insufficientScope)
            case "REAUTH_REQUIRED": return .forbidden(.reauthRequired)
            case "ACCOUNT_FROZEN": return .forbidden(.accountFrozen)
            case "ACCOUNT_DELETED": return .forbidden(.accountDeleted)
            default: return .forbidden(.other)
            }
        case 404: return .notFound
        case 409 where code == "WIPE_IN_PROGRESS": return .wipeInProgress
        case 410: return code == "EXPORT_EXPIRED" ? .exportExpired : .resyncRequired
        case 429: return .rateLimited(retryAfter: retryAfter.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) })
        case 501: return .notImplemented
        case 500...599: return .server(status: status, code: code, requestID: envelope?.requestId)
        default: return .unexpectedStatus(status)
        }
    }

    // MARK: Errors and retry

    static func map(_ error: URLError) -> APIError {
        switch error.code {
        case .cancelled: return .cancelled
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
        case .timedOut: return .timedOut
        case .appTransportSecurityRequiresSecureConnection: return .insecureEndpoint
        default: return .transport(error.code.rawValue)
        }
    }

    static func classify(_ error: Error) -> APIError {
        if let api = error as? APIError { return api }
        if error is CancellationError { return .cancelled }
        if let url = error as? URLError { return map(url) }
        return .malformedResponse
    }

    /// nil means "don't retry". Only idempotent failures that are plausibly transient qualify.
    private func retryDelay(for failure: APIError, attempt: Int) -> TimeInterval? {
        switch failure {
        case .timedOut:
            return retry.delay(forAttempt: attempt, jitter: jitter())
        case .transport(let code) where code == URLError.networkConnectionLost.rawValue || code == URLError.cannotConnectToHost.rawValue:
            return retry.delay(forAttempt: attempt, jitter: jitter())
        case .server(let status, _, _) where [502, 503, 504].contains(status):
            return retry.delay(forAttempt: attempt, jitter: jitter())
        case .rateLimited(let retryAfter):
            let wait = retryAfter ?? retry.delay(forAttempt: attempt, jitter: jitter())
            return wait <= retry.maxDelay ? max(0, wait) : nil        // a long Retry-After is the caller's decision
        default:
            return nil
        }
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw APIError.cancelled }
    }
}
