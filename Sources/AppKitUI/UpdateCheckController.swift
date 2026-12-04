import AppKit
import UIModel
import UpdateCheckKit

/// User-facing alert description produced by `UpdateCheckController`.
public struct UpdateCheckAlertContent: Equatable, Sendable {
    public let title: String
    public let message: String
    public let primaryActionTitle: String
    public let secondaryActionTitle: String?
    public let tertiaryActionTitle: String?

    public init(
        title: String,
        message: String,
        primaryActionTitle: String,
        secondaryActionTitle: String? = nil,
        tertiaryActionTitle: String? = nil
    ) {
        self.title = title
        self.message = message
        self.primaryActionTitle = primaryActionTitle
        self.secondaryActionTitle = secondaryActionTitle
        self.tertiaryActionTitle = tertiaryActionTitle
    }
}

public enum UpdateCheckAlertChoice: Equatable, Sendable {
    case primary
    case secondary
    case dismiss
}

/// Coordinates user-triggered update checks (ADR-027): never runs automatically,
/// displays honest status in German, and opens only verified HTTPS URLs on
/// `UpdateCheckEndpoint.allowedHost` in the user's browser.
@MainActor
public final class UpdateCheckController {
    private let checker: UpdateChecker
    private let currentIdentity: () -> ProductIdentity
    private let openBrowserURL: @MainActor (URL) -> Bool
    private let presentAlert: @MainActor (UpdateCheckAlertContent) -> UpdateCheckAlertChoice
    private var isChecking = false

    public init(
        checker: UpdateChecker = UpdateChecker(),
        currentIdentity: @escaping () -> ProductIdentity = { ProductIdentity.from(bundle: .main) },
        openBrowserURL: (@MainActor (URL) -> Bool)? = nil,
        presentAlert: (@MainActor (UpdateCheckAlertContent) -> UpdateCheckAlertChoice)? = nil
    ) {
        self.checker = checker
        self.currentIdentity = currentIdentity
        self.openBrowserURL = openBrowserURL ?? { Self.openVerifiedURL($0) }
        self.presentAlert = presentAlert ?? { Self.runModalAlert($0) }
    }

    /// Opens a verified update URL in the user's browser. Only HTTPS URLs on
    /// `UpdateCheckEndpoint.allowedHost` reach `NSWorkspace`; AISM requests
    /// nothing here. Pinned in `NetworkBoundaryPinningTests`.
    @MainActor
    public static func openVerifiedURL(_ url: URL) -> Bool {
        guard UpdateCheckEndpoint.isAllowedBrowserURL(url) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// Starts one update check if none is already in flight.
    public func checkForUpdates() {
        guard !isChecking else { return }
        isChecking = true
        Task { [weak self] in
            guard let self else { return }
            _ = await self.runCheck()
        }
    }

    /// Async entry point used by tests and direct callers. Returns `nil` when
    /// another check is already in flight.
    @discardableResult
    public func performCheck() async -> UpdateCheckResult? {
        guard !isChecking else { return nil }
        isChecking = true
        return await runCheck()
    }

    private func runCheck() async -> UpdateCheckResult {
        defer { isChecking = false }

        let identity = currentIdentity()
        let result = await checker.check(
            currentVersion: identity.version,
            currentBuild: identity.build)
        handle(result)
        return result
    }

    private func handle(_ result: UpdateCheckResult) {
        let content = Self.alertContent(for: result)
        let choice = presentAlert(content)
        if case .updateAvailable(_, _, _, let releaseNotesURL, let dmgURL) = result {
            switch choice {
            case .primary:
                _ = openBrowserURL(dmgURL)
            case .secondary:
                _ = openBrowserURL(releaseNotesURL)
            case .dismiss:
                break
            }
        }
    }

    public static func alertContent(for result: UpdateCheckResult) -> UpdateCheckAlertContent {
        switch result {
        case .upToDate(let currentVersion, let currentBuild):
            return UpdateCheckAlertContent(
                title: "AISessionMonitor ist aktuell",
                message:
                    "Version \(currentVersion) (Build \(currentBuild)) ist die neueste verfügbare Version.",
                primaryActionTitle: "OK")
        case .updateAvailable(let version, let build, let sha256, _, _):
            return UpdateCheckAlertContent(
                title: "Update verfügbar: Version \(version)",
                message:
                    "Version \(version) (Build \(build)) ist verfügbar und kryptografisch geprüft.\n\nSHA-256:\n\(sha256)\n\nDer Download wird im Browser geöffnet.",
                primaryActionTitle: "Download im Browser öffnen",
                secondaryActionTitle: "Release Notes öffnen",
                tertiaryActionTitle: "Später")
        case .unavailable(let reason):
            return UpdateCheckAlertContent(
                title: "Update-Prüfung nicht möglich",
                message: failureMessage(for: reason),
                primaryActionTitle: "OK")
        }
    }

    private static func failureMessage(for reason: UpdateCheckFailureReason) -> String {
        switch reason {
        case .unconfiguredPublicKey:
            return
                "Die kryptografische Update-Prüfung ist in diesem Build noch nicht konfiguriert."
        case .invalidCurrentVersion:
            return
                "Die aktuelle Entwicklungs- oder lokale Build-Version lässt sich nicht mit einem Release vergleichen."
        case .endpointNotAllowed:
            return "Die konfigurierte Update-Adresse ist nicht zulässig."
        case .networkError:
            return
                "Der Update-Server konnte nicht erreicht werden. Prüfe deine Internetverbindung und versuche es später erneut."
        case .httpError(let status):
            return "Der Update-Server antwortete mit HTTP \(status)."
        case .invalidManifest:
            return "Die empfangene Update-Information ist ungültig und wurde verworfen."
        case .invalidSignature:
            return
                "Die Signatur der Update-Information ist ungültig. Der Vorgang wurde aus Sicherheitsgründen abgebrochen."
        }
    }

    @MainActor
    private static func runModalAlert(_ content: UpdateCheckAlertContent) -> UpdateCheckAlertChoice {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = content.title
        alert.informativeText = content.message
        alert.addButton(withTitle: content.primaryActionTitle)
        if let secondary = content.secondaryActionTitle {
            alert.addButton(withTitle: secondary)
        }
        if let tertiary = content.tertiaryActionTitle {
            let dismissButton = alert.addButton(withTitle: tertiary)
            dismissButton.keyEquivalent = "\u{1b}"
        }
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            return .primary
        case .alertSecondButtonReturn:
            return content.secondaryActionTitle != nil ? .secondary : .dismiss
        default:
            return .dismiss
        }
    }
}
