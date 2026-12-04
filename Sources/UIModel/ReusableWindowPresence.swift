/// Whether a single-instance window (settings, onboarding, diagnostics) is
/// open from the user's point of view. Open covers every state between the
/// show and the close: in front, behind other windows, minimised, on another
/// Space or ordered out for a browser hand-off.
///
/// Showing an open window again brings back the one the user has, with its
/// page, size and position; only a closed window opens fresh (operator
/// feedback 2026-10-03: opening must not switch pages or jump).
public struct ReusableWindowPresence: Equatable, Sendable {
    public enum Opening: Equatable, Sendable {
        /// The window was closed (or never shown): apply the opening layout.
        case fresh
        /// The window is still open: bring it back as it is.
        case alreadyOpen
    }

    public private(set) var isOpen = false

    public init() {}

    public mutating func show() -> Opening {
        defer { isOpen = true }
        return isOpen ? .alreadyOpen : .fresh
    }

    public mutating func didClose() {
        isOpen = false
    }
}
