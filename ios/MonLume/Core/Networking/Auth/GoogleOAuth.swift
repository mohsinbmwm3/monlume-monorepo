import Foundation

/// Google's side of Gmail access. Separate from MonLume's own sign-in in every way: another client, other endpoints, another Keychain item.
/// An iOS client has no secret. The client id comes from the untracked `Config/Local.xcconfig`, so Gmail stays unavailable until the owner of
/// a Google Cloud project supplies one. See docs/DATA-SOURCES.md.
enum GoogleOAuth {
    /// The narrowest scope that can read an attachment. `gmail.metadata` can't, and it can't search either.
    static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    static let keychainAccount = "gmail-refresh-token"

    static func configuration(clientID: String) -> OAuthConfiguration? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.range(of: #"^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil else { return nil }
        let c = OAuthConfiguration(issuer: URL(string: "https://accounts.google.com")!, authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
                                   tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!, revocationEndpoint: URL(string: "https://oauth2.googleapis.com/revoke")!,
                                   clientID: clientID, redirectURI: URL(string: "com.googleusercontent.apps.\(clientID.dropLast(suffix.count)):/oauth2redirect")!,
                                   scopes: [scope], provider: .google)
        return (try? c.validate()) == nil ? nil : c
    }
    static func configuration(bundle: Bundle = .main) -> OAuthConfiguration? {
        (bundle.object(forInfoDictionaryKey: "MonLumeGoogleClientID") as? String).flatMap { configuration(clientID: $0) }
    }
}
