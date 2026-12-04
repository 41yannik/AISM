import Foundation
import DomainCore

public enum NavigationFailure: Equatable {
    case appGone
    case raiseFailed
    case wrongAppInFront
    case wrongWindowInFront
    case timedOut
    /// The right app is in front but this host does not expose enough through
    /// Accessibility to prove WHICH of its windows is. Deliberately distinct
    /// from `wrongWindowInFront`: that one is a statement, this one is the
    /// absence of one, and the two need different words to the user.
    case unverifiable
    /// No frontmost app could be observed at all, so neither the app nor the
    /// window is proven. Kept apart from `unverifiable`, whose message tells
    /// the user the app IS in front; nobody observed that here. In memory
    /// only: it is recorded under the persisted `unverifiable` class.
    case frontmostUnreadable
    /// The Window-menu route could not read every menu item, so it could not
    /// prove which item is the target and pressed none. In memory only: it is
    /// recorded under the persisted `unverifiable` class.
    case menuUnreadable
    /// No window currently holds the target's workspace, so there is nothing to
    /// jump to. Not a failure of the mechanism: the destination is gone.
    case targetNotOpen
    /// The jump was ended before it could answer. Nothing was refused.
    case cancelled
}

public enum NavigationOutcome: Equatable {
    case verified
    case failed(NavigationFailure)
}

/// Transactional navigation, step 3: seen is only earned by a VERIFIED
/// switch. The observed post-raise state must match the exact target.
public enum NavigationVerifier {
    public static func verify(
        target: WindowFingerprint,
        observedFrontmostBundleID: String?,
        observedFocusedWindowToken: WindowToken?
    ) -> NavigationOutcome {
        // No frontmost app could be observed at all. That says nothing about
        // which app is in front, so it must not claim the wrong one, or the
        // right one, is.
        guard let observedBundleID = observedFrontmostBundleID else {
            return .failed(.frontmostUnreadable)
        }
        guard observedBundleID == target.hostBundleID else {
            return .failed(.wrongAppInFront)
        }
        // The right app is in front but its focused window cannot be read.
        // That is the absence of a statement, not a slow host: a timeout is
        // reserved for a deadline that passed while the window WAS observable.
        guard let focused = observedFocusedWindowToken else {
            return .failed(.unverifiable)
        }
        guard focused == target.windowToken else {
            return .failed(.wrongWindowInFront)
        }
        return .verified
    }
}
