import Foundation

/// Gmail access for this build. Without a Google client id there is nothing to connect to, and the app says so.
enum GmailFactory {
    @MainActor
    static func make(store: AppStore) -> GmailImporter {
        guard let config = GoogleOAuth.configuration() else { return GmailImporter(store: store, access: nil, gmail: nil) }
        let credential = KeychainRefreshTokenStore(account: GoogleOAuth.keychainAccount)
        let session = OAuthSession(config: config, runner: SystemAuthorizationRunner(), store: credential)
        return GmailImporter(store: store,
                             access: .init(connect: { try await session.signIn() }, disconnect: { await session.signOut() }, hasCredential: { (try? credential.loadRefreshToken()) != nil }),
                             gmail: GmailClient(transport: URLSessionTransport(requestTimeout: 30, resourceTimeout: 120), tokens: session))
    }
}
