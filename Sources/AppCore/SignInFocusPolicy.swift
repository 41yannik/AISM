import DomainCore

/// Who holds the foreground while a browser sign-in runs.
///
/// A sign-in that goes through the browser must leave the browser page fully
/// visible, whatever the reason the settings would otherwise cover it (an
/// active AISM, or a window of an accessory app floating over a full-screen
/// browser Space). So AISM orders its settings window out and steps back
/// before the sign-in starts, never activates itself afterwards, and brings
/// the window back, without activation, when the sign-in ends one way or
/// another. The controller, sheet and "Anmeldung im Browser abschließen"
/// state stay alive meanwhile.
public enum SignInFocusPolicy {
    /// True when starting this sign-in opens a page in the browser: a
    /// background login and the key-page route do. A Terminal login takes
    /// the foreground itself with its own window, and the PKCE flow opens
    /// its page from the sheet with its own listener.
    public static func opensBrowser(for signIn: UsageAccountSignInCapability) -> Bool {
        switch signIn {
        case .backgroundCLI, .apiKeyPage: return true
        case .terminalCLI, .oauthPKCE: return false
        }
    }

    public static func yieldsActivation(for signIn: UsageAccountSignInCapability) -> Bool {
        opensBrowser(for: signIn)
    }

    /// Only a background login hides the window: it has an end event that
    /// brings the window back. A key page has none, and the user comes back
    /// to paste the key, so the settings stay where they are.
    public static func hidesSettings(for signIn: UsageAccountSignInCapability) -> Bool {
        if case .backgroundCLI = signIn { return true }
        return false
    }

    /// Finishing, failing or cancelling a sign-in restores the window that was
    /// hidden for it. It never takes the foreground back.
    public static let restoresSettingsWhenSignInEnds = true
    public static let activatesWhenSignInFinishes = false
}

/// Whether the settings window was hidden for a browser hand-off and may be
/// brought back. A window the user reopened or closed in the meantime is not
/// restored over their choice.
public struct SettingsVisibilityHandoff: Equatable, Sendable {
    public private(set) var hiddenForHandoff = false

    public init() {}

    /// Returns true when the window must now be ordered out.
    public mutating func hide(isVisible: Bool) -> Bool {
        guard isVisible else { return false }
        hiddenForHandoff = true
        return true
    }

    /// Returns true when the window must now be ordered back.
    public mutating func restore() -> Bool {
        guard hiddenForHandoff else { return false }
        hiddenForHandoff = false
        return true
    }

    /// The user opened or closed the settings themselves.
    public mutating func userChoseVisibility() {
        hiddenForHandoff = false
    }
}
