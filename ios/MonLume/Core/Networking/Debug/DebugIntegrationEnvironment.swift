#if DEBUG
import Foundation

/// DEBUG ONLY. Wires the networking stack to the local mock backend (http://127.0.0.1:8787) with synthetic identities.
/// Nothing here touches the local store, vault or Keychain, and none of it exists in a Release build.
@MainActor
final class DebugIntegrationEnvironment {
    let configuration: APIConfiguration
    let identity: LocalIdentityAuthentication
    let viewModel: BackendIntegrationViewModel

    /// Throws only if the local configuration is invalid (for example in a Release build, which never compiles this).
    init(initial: LocalIdentityAuthentication.Identity? = .alice) throws {
        let config = try APIEnvironments.configuration(for: .local)
        let auth = LocalIdentityAuthentication(identity: initial)
        let client = DefaultAPIClient(configuration: config,
                                      transport: URLSessionTransport(requestTimeout: config.requestTimeout),
                                      authentication: auth)
        let from = APIDate("2026-12-01")!, to = APIDate("2026-12-31")!     // the synthetic data's reporting month
        self.configuration = config
        self.identity = auth
        self.viewModel = BackendIntegrationViewModel(repository: APIInsightsRepository(client: client), from: from, to: to)
    }

    /// Switches the synthetic identity. Everything fetched for the previous identity is dropped first.
    func switchIdentity(_ new: LocalIdentityAuthentication.Identity?) {
        viewModel.reset()
        identity.identity = new
    }
}
#endif
