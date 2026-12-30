import Foundation

enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

/// A typed request description. `Response` is the DTO the endpoint returns, so call sites can't mismatch them.
struct Endpoint<Response: Decodable> {
    let method: HTTPMethod
    let path: String
    var query: [URLQueryItem] = []
    /// `/health` is public; everything else needs credentials.
    var requiresAuthentication = true
    /// JSON request body, already encoded. Sent with `Content-Type: application/json`.
    var body: Data?
    /// Safe to repeat after a transient failure. GET always is; a push is too, because every mutation carries a durable id.
    var isIdempotent: Bool? = nil
    /// Success statuses the contract documents for this route. Any other 2xx is treated as a malformed answer.
    var successStatuses: Set<Int> = [200]
    /// Overrides the configuration's timeout for this call.
    var timeout: TimeInterval?
    /// Checked after decoding, for example the schema version. Throw an `APIError` to reject the response.
    var validate: (Response) throws -> Void = { _ in }
}

extension Endpoint {
    var canRetry: Bool { isIdempotent ?? (method == .get) }
}
