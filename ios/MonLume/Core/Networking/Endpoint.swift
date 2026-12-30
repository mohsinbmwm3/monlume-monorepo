import Foundation

enum HTTPMethod: String {
    case get = "GET"
    // Mutating methods are added with the sync milestone. This milestone is read-only.
}

/// A typed request description. `Response` is the DTO the endpoint returns, so call sites can't mismatch them.
struct Endpoint<Response: Decodable> {
    let method: HTTPMethod
    let path: String
    var query: [URLQueryItem] = []
    /// `/health` is public; everything else needs credentials.
    var requiresAuthentication = true
    /// Overrides the configuration's timeout for this call.
    var timeout: TimeInterval?
    /// Checked after decoding, for example the schema version. Throw an `APIError` to reject the response.
    var validate: (Response) throws -> Void = { _ in }
}
