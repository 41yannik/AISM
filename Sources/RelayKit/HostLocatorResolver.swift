import CryptoKit
import Foundation
import HookContract

/// What the relay learned about the window the agent is sitting in.
public struct HostLocator: Equatable, Sendable {
    /// Fixed classification token, e.g. "vsCodeFamily".
    public var program: String?
    /// `"<class>:<16 hex>"`, derived from the host's own session variable, or a
    /// strictly numeric pane identifier. Never a path, never a socket, never a
    /// handle.
    public var windowToken: String?

    public init(program: String? = nil, windowToken: String? = nil) {
        self.program = program
        self.windowToken = windowToken
    }

    public var isEmpty: Bool { program == nil && windowToken == nil }
}

/// Records the window identity at hook time instead of searching for it later.
///
/// The window this agent runs in is knowable exactly, once, in the hook
/// process: it inherits the host's environment. Reconstructing it afterwards
/// from window titles cannot work for the case that matters. Two worktrees of
/// one repository present an identical folder name to every Electron editor,
/// and a name alone may never bind.
public enum HostLocatorResolver {

    /// Variables that identify a WINDOW or PANE. Each is hashed before it
    /// travels, except the pane identifiers, which are matched against a
    /// pattern so strict that they cannot carry a path or a secret.
    ///
    /// `VSCODE_IPC_HOOK_CLI` is a live IPC socket path and `TMUX` contains a
    /// server socket: both are handles and are ONLY ever stored hashed. The
    /// hash keeps the discriminating power (same window means same token)
    /// without keeping the handle.
    private static let hashedWindowKeys: [(key: String, program: HostProgramClass)] = [
        ("VSCODE_IPC_HOOK_CLI", .vsCodeFamily),
        ("ITERM_SESSION_ID", .iterm),
        ("TERM_SESSION_ID", .appleTerminal),
        ("TMUX", .tmux),
    ]

    /// Opaque numeric identifiers a host CLI needs verbatim to address a pane.
    private static let rawPaneKeys: [(key: String, program: HostProgramClass)] = [
        ("WEZTERM_PANE", .wezterm),
        ("KITTY_WINDOW_ID", .kitty),
        ("TMUX_PANE", .tmux),
    ]

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HostLocator {
        HostLocator(
            program: program(environment)?.rawValue,
            windowToken: windowToken(environment))
    }

    /// The host classification. `TERM_PROGRAM` is the documented, shared way
    /// every one of these announces itself.
    static func program(_ environment: [String: String]) -> HostProgramClass? {
        switch (environment["TERM_PROGRAM"] ?? "").lowercased() {
        case "apple_terminal": return .appleTerminal
        case "iterm.app": return .iterm
        case "vscode": return .vsCodeFamily
        case "wezterm": return .wezterm
        case "ghostty": return .ghostty
        case "warpterminal", "warp": return .warp
        case "tmux": return .tmux
        default: break
        }
        // Some hosts set no TERM_PROGRAM but do set their own marker.
        if environment["KITTY_WINDOW_ID"] != nil { return .kitty }
        if environment["ALACRITTY_WINDOW_ID"] != nil { return .alacritty }
        if environment["VSCODE_IPC_HOOK_CLI"] != nil { return .vsCodeFamily }
        // Native VS Code extensions (including the Claude and Codex
        // extensions measured on 1.130) intentionally omit TERM_PROGRAM and
        // VSCODE_IPC_HOOK_CLI, but do inherit VSCODE_PID. It identifies the
        // host family, not a particular window, so it must never become a
        // window token.
        if sanitizedPID(environment["VSCODE_PID"]) != nil { return .vsCodeFamily }
        if environment["TMUX"] != nil { return .tmux }
        return nil
    }

    private static func sanitizedPID(_ value: String?) -> Int32? {
        guard let value,
            !value.isEmpty,
            value.count <= 10,
            value.allSatisfy(\.isNumber),
            let pid = Int32(value),
            pid > 0
        else { return nil }
        return pid
    }

    static func windowToken(_ environment: [String: String]) -> String? {
        // A raw pane identifier wins: a host CLI can act on it directly, and
        // the pattern makes it structurally harmless.
        for (key, program) in rawPaneKeys {
            guard let value = environment[key], let pane = sanitizedPane(value) else { continue }
            return "\(program.rawValue):\(pane)"
        }
        for (key, program) in hashedWindowKeys {
            guard let value = environment[key],
                !value.isEmpty,
                value.utf8.count <= 4_096
            else { continue }
            return "\(program.rawValue):\(digest(value))"
        }
        return nil
    }

    /// `%7` or `7`, at most ten digits. Anything else is refused rather than
    /// truncated: a value that does not look like a pane id is not one.
    static func sanitizedPane(_ value: String) -> String? {
        let trimmed = value.hasPrefix("%") ? String(value.dropFirst()) : value
        guard HostLocatorContract.isPaneIdentifier(trimmed) else { return nil }
        return trimmed
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

}
