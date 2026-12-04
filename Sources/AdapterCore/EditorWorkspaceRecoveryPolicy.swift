import DomainCore

/// Decides whether an editor CLI may address an already-open workspace.
///
/// `--reuse-window` is destructive when its path is not actually open: an
/// Electron editor may replace the currently active workspace. A project name
/// or a process relationship cannot distinguish same-named worktrees, so only
/// a fresh unique resolution with direct workspace/window evidence is enough.
public enum EditorWorkspaceRecoveryPolicy {

    public static func permitsExactReuse(
        resolution: WindowResolution?,
        target: WindowFingerprint,
        family: HostFamily,
        sessionProcessIsLive: Bool,
        workspaceIsDirectory: Bool
    ) -> Bool {
        guard family == .vsCodeFamily,
            sessionProcessIsLive,
            workspaceIsDirectory,
            case .unique(let resolved, _, let reasons) = resolution,
            resolved == target
        else {
            return false
        }
        return reasons.contains(.workspaceRootMatch)
            || reasons.contains(.cwdWorktreeMatch)
            || reasons.contains(.windowLocatorMatch)
    }
}
