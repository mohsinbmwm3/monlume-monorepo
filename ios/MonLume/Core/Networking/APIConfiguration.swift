import Foundation

/// Where the app talks to. Only `.local` may use plain HTTP, and only in Debug builds against a loopback host.
enum APIEnvironmentKind: String, Equatable, CaseIterable {
    case local, development, production
}

enum APIConfigurationError: Error, Equatable {
    case notConfigured                 // no approved URL exists for this environment yet
    case invalidURL
    case insecureTransport             // anything other than https outside the Debug loopback case
    case environmentNotAllowed         // `.local` in a Release build
}

/// Validated, immutable network settings. Construct through `make`, which enforces the transport rules.
struct APIConfiguration: Equatable {
    let kind: APIEnvironmentKind
    let baseURL: URL
    var requestTimeout: TimeInterval = 15
    var maxResponseBytes = 2 * 1024 * 1024

    /// True only in Debug builds. A parameter on `make` lets tests exercise the Release rules.
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// Local mock server used by the Debug integration environment. Synthetic data only.
    static let localMockURL = URL(string: "http://127.0.0.1:8787")!

    static func make(kind: APIEnvironmentKind, baseURL: URL?, isDebugBuild: Bool = APIConfiguration.isDebugBuild) throws -> APIConfiguration {
        guard let baseURL else { throw APIConfigurationError.notConfigured }
        guard let comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased(), let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil, comps.query == nil, comps.fragment == nil
        else { throw APIConfigurationError.invalidURL }

        switch kind {
        case .production, .development:
            guard scheme == "https" else { throw APIConfigurationError.insecureTransport }
        case .local:
            guard isDebugBuild else { throw APIConfigurationError.environmentNotAllowed }
            let loopback = loopbackHosts.contains(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
            // Plain HTTP is allowed only to a loopback host. Anything else must be https.
            guard scheme == "https" || (scheme == "http" && loopback) else { throw APIConfigurationError.insecureTransport }
        }
        return APIConfiguration(kind: kind, baseURL: baseURL)
    }

    /// The URL for a path under the base URL. Rejects absolute URLs and path tricks so a request can never leave the host.
    func url(path: String, query: [URLQueryItem]) throws -> URL {
        guard path.hasPrefix("/"), !path.contains(".."), !path.contains("//"), !path.contains("?"), !path.contains("#") else {
            throw APIError.invalidRequest("path")
        }
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw APIError.invalidRequest("base") }
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = basePath + path
        comps.queryItems = query.isEmpty ? nil : query
        guard let url = comps.url, url.host?.lowercased() == baseURL.host?.lowercased() else { throw APIError.invalidRequest("url") }
        return url
    }
}

/// Per-environment base URLs. Development and production have no approved stack yet, so they report `notConfigured`
/// instead of guessing a hostname. Fill these in only after the owner approves a deployed stack.
enum APIEnvironments {
    static let developmentURL: URL? = nil
    static let productionURL: URL? = nil

    static func configuration(for kind: APIEnvironmentKind) throws -> APIConfiguration {
        switch kind {
        case .local: return try APIConfiguration.make(kind: .local, baseURL: APIConfiguration.localMockURL)
        case .development: return try APIConfiguration.make(kind: .development, baseURL: developmentURL)
        case .production: return try APIConfiguration.make(kind: .production, baseURL: productionURL)
        }
    }
}
