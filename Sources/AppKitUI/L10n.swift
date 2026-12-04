import Foundation

/// Localized UI strings, resolved without ever trapping.
///
/// Deliberately not `Bundle.module`. SwiftPM generates that accessor with a
/// `fatalError` for the "resource bundle not found" case, so a packaging slip
/// does not degrade a screen, it kills the process. The Info & Datenschutz tab
/// was the only screen reaching for module resources, and opening it took the
/// whole app down with EXC_BREAKPOINT inside `Bundle.module`'s initializer
/// (crash report 2026-08-10 14:56, an .app built without the resource bundle
/// beside its binary). A settings tab must not be able to terminate the app.
///
/// The second failure mode this closes is the one the settings view already
/// carried a note about: with the bundle missing, `String(localized:)` returned
/// the raw key, so the packaged app displayed "settings.info.title" as a
/// heading. Every lookup now carries the German text as its fallback, so the
/// worst case is an untranslated build, not a broken or fatal one.
enum L10n {
    /// Anchor for `Bundle(for:)`, which finds the framework/bundle this code
    /// was loaded from.
    private final class BundleToken {}

    /// The module's resource bundle, or nil when it was not packaged.
    ///
    /// Resolved once and cached, mirroring the locations SwiftPM's own accessor
    /// searches — minus the trap at the end.
    static let resourceBundle: Bundle? = {
        let name = "AISessionMonitor_AppKitUI.bundle"
        let candidates = [
            Bundle.main.resourceURL,
            Bundle(for: BundleToken.self).resourceURL,
            Bundle.main.bundleURL,
            // Built products directory when running from a test host.
            Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent(),
        ]
        for case let directory? in candidates {
            let url = directory.appendingPathComponent(name)
            if let bundle = Bundle(url: url) { return bundle }
        }
        return nil
    }()

    /// - Parameter fallback: shown when the resource bundle is missing or the
    ///   key is absent. Never optional: a caller that cannot say what the string
    ///   means in German has no business asking for it.
    static func text(_ key: String, default fallback: String) -> String {
        guard let resourceBundle else { return fallback }
        // `localizedString(forKey:value:table:)` returns `value` for a missing
        // key, where `String(localized:)` returns the key itself.
        return resourceBundle.localizedString(forKey: key, value: fallback, table: nil)
    }
}
