import Darwin
import DomainCore
import Foundation

/// The stdout answer Antigravity reads back from a hook handler.
///
/// Antigravity documents `decision` for `PreToolUse` and `Stop` in `hooks.md`.
/// Omitting stdout there can be read as a denial, which would block
/// `ask_question`, `ask_permission`, or blocking `notify_user` prompts, or stop
/// completion.
///
/// `"allow"` is the observation-only value for those two events: on
/// `PreToolUse` it defers to the next hook and Antigravity's default policy
/// (only `auto_approve` skips a prompt), and on `Stop` any value other than
/// `"continue"` lets the stop complete. AISM emits neither `auto_approve` nor
/// `"continue"`, so it approves nothing on the user's behalf and never extends
/// a turn.
///
/// Every other event receives `{}` (including `SessionStart`, `PreInvocation`,
/// `PostToolUse`, and names Antigravity does not define such as `StopFailure`
/// or `PermissionRequest`). The answer follows only `--hook-event` declared by
/// the installer. A hook without `--hook-event` receives `{}` because payload
/// fields never select a decision.
///
/// Providers other than Antigravity print nothing: their hook contracts do not
/// read stdout, and `--codex-hook-response` handles Codex.
/// Source: https://antigravity.google/docs/hooks/ ("Input and output contract").
public enum AntigravityHookResponse {
    public static let providerID = "antigravity"

    /// The exact stdout text for one hook invocation.
    ///
    /// - Parameter declaredHookEvent: the installer's `--hook-event` value, or
    ///   nil when the hook command does not state one. The mapped wire name is
    ///   not used, because it can differ from the client's event (an
    ///   `ask_question` PreToolUse maps to `Notification`).
    public static func text(declaredHookEvent: String?) -> String {
        switch declaredHookEvent {
        case "PreToolUse", "Stop":
            return #"{"decision":"allow"}"#
        default:
            return "{}"
        }
    }

    /// Writes the answer for `provider` and nothing for any other provider.
    ///
    /// Always answers according to `declaredHookEvent` even when payload
    /// mapping fails so an unexpected Antigravity payload on `PreToolUse` or
    /// `Stop` never blocks a user prompt or turn completion.
    public static func emit(
        provider: String,
        declaredHookEvent: String?,
        to handle: FileHandle = .standardOutput
    ) {
        // Compare the canonical id, so an alias (`agy`) is answered too.
        guard AIProviderCatalog.canonicalID(provider) == providerID else { return }
        let answer = text(declaredHookEvent: declaredHookEvent)
        // A client that closed stdout early must not raise SIGPIPE or an
        // exception and kill the relay before the event is sent.
        HookStdio.write(answer + "\n", to: handle)
    }
}
