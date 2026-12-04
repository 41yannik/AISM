import Foundation

/// What an "Erlauben" press does for one macOS permission.
public enum PermissionRequestRoute: Equatable, Sendable {
    /// Ask macOS to show its own prompt.
    case systemPrompt
    /// Open the matching System Settings pane.
    case systemSettings
}

/// macOS shows a permission prompt once; after that the request call returns
/// quietly and the button would seem dead. So the first press of "Erlauben"
/// asks for the prompt, and every later press while the permission is still
/// missing opens the System Settings pane, where the user can always act.
/// A granted permission also routes to the pane (macOS cannot revoke it on
/// request). Kept in memory: a new launch starts with the prompt again, which
/// at worst costs one quiet press. Used from the UI only, on the main actor.
@MainActor
public final class PermissionRequestRouter {
    private var hasRequested = false

    public init() {}

    public func route(isGranted: Bool) -> PermissionRequestRoute {
        if isGranted || hasRequested { return .systemSettings }
        hasRequested = true
        return .systemPrompt
    }
}
