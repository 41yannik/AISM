import ApplicationServices
import Foundation

/// Traces an Accessibility element back to the process that owns it.
///
/// The panel E2E run may execute on a machine where another instance of the
/// same bundle identifier is already running. Without this check, a click and a
/// frontmost observation could concern that other instance, and the run would
/// be ambiguous evidence presented as exact acceptance. The R4 status note has
/// been recording exactly that situation as a skip.
///
/// One rule, and it is core rule 1 applied to element selection: a PID query
/// that does not succeed means "not owned". Never "probably mine".
enum AXOwnership {

    static func isOwned(_ element: AXUIElement, by pid: pid_t) -> Bool {
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success else {
            // Unreadable is not evidence of ownership.
            return false
        }
        return owner == pid
    }

    /// The elements of `candidates` that belong to `pid`, in input order.
    static func owned(_ candidates: [AXUIElement], by pid: pid_t) -> [AXUIElement] {
        candidates.filter { isOwned($0, by: pid) }
    }
}
