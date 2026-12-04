import AppKit
import DomainCore

/// Opens a catalog sign-in page of the key-page route (ADR-021 amendment
/// 2026-10-24, route c) in the user's browser. Only a page the catalog
/// allowlist accepts (https, `UsageAccountCatalog.signInPageHosts`) reaches
/// `NSWorkspace`; AISM itself requests nothing here. The network pin binds
/// this one call site to that allowlist.
enum SignInPageOpener {
    @MainActor
    static func open(_ page: URL) -> Bool {
        guard UsageAccountCatalog.isDocumentedSignInPage(page) else { return false }
        return NSWorkspace.shared.open(page)
    }
}
