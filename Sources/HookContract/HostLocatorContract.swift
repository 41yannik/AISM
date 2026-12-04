import Foundation

/// Which kind of terminal or editor the agent is running inside. A fixed
/// vocabulary, never the raw variable.
///
/// This distinction is what keeps the locator on the right side of the privacy
/// rule. `docs/release/data-inventory.md` forbids environment variables in the
/// wire and state model; `docs/improvement-and-mvp-plan.md` §15.1 explicitly
/// permits host-app information and normalized window features. A
/// classification is the permitted half; the variable itself never travels.
public enum HostProgramClass: String, CaseIterable, Sendable {
    case appleTerminal
    case iterm
    case vsCodeFamily
    case wezterm
    case kitty
    case tmux
    case ghostty
    case alacritty
    case warp
}

/// The wire vocabulary and shape rules for the host locator. Lives here, next
/// to the other wire validation, because this is the boundary an attacker
/// influenced value has to pass.
public enum HostLocatorContract {
    /// Identifier tier, like `notificationType`. Deliberately NOT the 4096-byte
    /// path tier: a locator is an identifier, and env values are
    /// attacker-influencable, so a newline must never reach a label.
    public static let maximumComponentBytes = 128

    public static func isKnownProgram(_ value: String) -> Bool {
        HostProgramClass(rawValue: value) != nil
    }

    /// `"<class>:<16 hex>"` for a hashed window handle, or `"<class>:<digits>"`
    /// for a pane identifier a host CLI needs verbatim.
    public static func isWellFormedWindowToken(_ value: String) -> Bool {
        guard value.utf8.count <= maximumComponentBytes else { return false }
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, isKnownProgram(String(parts[0])) else { return false }
        let payload = String(parts[1])
        if payload.count == 16, payload.allSatisfy(\.isHexDigit) { return true }
        return isPaneIdentifier(payload)
    }

    /// At most ten digits and nothing else. A value that does not look like a
    /// pane id is refused rather than truncated, so this form is structurally
    /// incapable of carrying a path or a secret.
    public static func isPaneIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 10 && value.allSatisfy(\.isNumber)
    }
}
