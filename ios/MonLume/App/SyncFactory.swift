import SwiftUI

/// Builds the sync service for the current build. Returns nil (sync unavailable, app fully local) unless an approved backend is configured:
///  - Debug builds launched with `-MonLumeLocalBackend` use the local mock with a synthetic identity (`-MonLumeLocalIdentity bob` for bob);
///  - any build with a complete OAuth configuration in Info.plist and an https `MonLumeAPIBaseURL` uses real sign-in (not yet exercised).
/// Release builds can never reach the local mock or the synthetic identity.
enum SyncFactory {
    @MainActor
    static func make(store: AppStore) -> SyncService? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-MonLumeLocalBackend"), let config = try? APIEnvironments.configuration(for: .local) {
            var identity: LocalIdentityAuthentication.Identity? = .alice
            if let i = args.firstIndex(of: "-MonLumeLocalIdentity"), i + 1 < args.count { identity = LocalIdentityAuthentication.Identity(rawValue: args[i + 1]) }
            let client = DefaultAPIClient(configuration: config, transport: URLSessionTransport(requestTimeout: config.requestTimeout),
                                          authentication: LocalIdentityAuthentication(identity: identity))
            return SyncService(store: store, client: client)
        }
        #endif
        guard let oauth = OAuthEnvironment.configuration(),
              let base = (Bundle.main.object(forInfoDictionaryKey: "MonLumeAPIBaseURL") as? String).flatMap(URL.init(string:)),
              let config = try? APIConfiguration.make(kind: .development, baseURL: base) else { return nil }
        let session = OAuthSession(config: oauth, runner: SystemAuthorizationRunner(), store: KeychainRefreshTokenStore())
        let client = DefaultAPIClient(configuration: config, transport: URLSessionTransport(requestTimeout: config.requestTimeout),
                                      authentication: BearerTokenAuthentication(source: session))
        return SyncService(store: store, client: client, auth: SyncSignIn(
            signIn: { try await session.signIn() },
            stepUp: { try await session.signIn(forceLogin: true, scopes: $0) },
            signOut: { _ = await session.signOut() },
            endStepUp: { await session.endStepUp() }))
    }
}

private struct SyncServiceKey: EnvironmentKey { static let defaultValue: SyncService? = nil }
extension EnvironmentValues {
    var syncService: SyncService? {
        get { self[SyncServiceKey.self] }
        set { self[SyncServiceKey.self] = newValue }
    }
}
