import Foundation
import Combine

/// Observable wrapper around the screen-recording permission, mirroring
/// `AXSettingsModel`: the AppKit layer injects the real preflight check so this
/// stays testable and free of CoreGraphics.
///
/// The permission exists because editors of the VS Code family do not expose
/// their workspace path over accessibility, so resolving *which* editor window
/// belongs to a session needs the window title. Until now the settings never
/// mentioned it: a user met it as a navigation failure toast after clicking a
/// session, which is the wrong moment to discover that a permission exists.
@MainActor
public final class ScreenRecordingSettingsModel: ObservableObject {
    @Published public private(set) var isGranted: Bool

    private let preflight: () -> Bool

    public init(preflight: @escaping () -> Bool) {
        self.preflight = preflight
        self.isGranted = preflight()
    }

    /// Re-reads the permission. macOS only hands a newly granted permission to
    /// a *restarted* process, so this reports what the running app can actually
    /// do, not what System Settings shows.
    @discardableResult
    public func refresh() -> Bool {
        let granted = preflight()
        let changed = granted != isGranted
        if changed { isGranted = granted }
        return changed
    }
}
