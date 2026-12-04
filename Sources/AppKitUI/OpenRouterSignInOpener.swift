import AccountKit
import AppKit

/// Opens the OpenRouter PKCE authorization page in the user's browser
/// (ADR-021 amended decision 4). The page sends the browser back to the
/// loopback listener on `port`; AISM itself requests nothing here.
enum OpenRouterSignInOpener {
    /// The same page as `UsageAccountCatalog.openRouterAuthorizationPage`;
    /// the literal stays here so the network pin can trace the host.
    static let authorizationBase = "https://openrouter.ai/auth"

    static func open(port: UInt16, challenge: String, state: String) -> Bool {
        guard let url = OpenRouterPKCE.authorizationURL(base: Self.authorizationBase, port: port, challenge: challenge, state: state)
        else { return false }
        return NSWorkspace.shared.open(url)
    }
}
