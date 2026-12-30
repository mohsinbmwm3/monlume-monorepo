import Foundation
#if canImport(AuthenticationServices) && canImport(UIKit)
import AuthenticationServices
import UIKit
/// System-browser sign-in (SFSafariViewController-class security: the app never sees the password).
@MainActor
final class SystemAuthorizationRunner: NSObject, AuthorizationSessionRunner, ASWebAuthenticationPresentationContextProviding {
    func run(url: URL, callbackScheme: String, ephemeral: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                if let callback { cont.resume(returning: callback) } else { cont.resume(throwing: error ?? OAuthError.cancelled) }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = ephemeral
            if !s.start() { cont.resume(throwing: OAuthError.cancelled) }
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}
#endif
