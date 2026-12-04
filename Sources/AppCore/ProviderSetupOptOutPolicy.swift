import Foundation
import UIModel

/// What a deliberate "remove hooks" means for the next launch.
///
/// Removing the hooks used to last exactly as long as the process: the flag
/// lived in memory, and the next launch reconciled every provider straight
/// back. From the outside the uninstall simply did not work, which is worse
/// than refusing it would have been.
///
/// Persisting the decision alone would be the other extreme, because the app
/// would then quietly stay out of the way forever without ever saying so. The
/// middle is to ask, once: the user removed the hooks, so the app does nothing
/// until it has offered to set them up again and been answered.
public enum ProviderSetupOptOutPolicy {

    public enum LaunchAction: Equatable, Sendable {
        /// No opt-out recorded: behave normally.
        case setUpAutomatically
        /// The user removed the hooks and has not been asked since. Offer once.
        case askWhetherToResume
        /// Asked and declined. Never set up unattended, never ask again.
        case staySilent
    }

    /// - Parameters:
    ///   - optedOut: the user removed the hooks and has not installed since.
    ///   - reofferDeclined: the user answered the offer with no.
    public static func onLaunch(
        optedOut: Bool,
        reofferDeclined: Bool
    ) -> LaunchAction {
        guard optedOut else { return .setUpAutomatically }
        return reofferDeclined ? .staySilent : .askWhetherToResume
    }

    /// Whether an unattended reconcile may write at all.
    ///
    /// Deliberately independent of the answer to the offer: as long as an
    /// opt-out stands, no unattended path writes, whether or not the question
    /// has been asked yet. Asking is a UI event; not writing is the promise.
    ///
    /// `onboardingPending` holds every unattended write back until first-run
    /// setup is finished: the integration consent is asked on the tools page,
    /// and an install before that answer would be a decision made for the user.
    /// Once setup is completed the flag is false and nothing changes for
    /// existing installations.
    public static func mayReconcileUnattended(
        optedOut: Bool,
        onboardingPending: Bool = false
    ) -> Bool {
        !optedOut && !onboardingPending
    }

    /// The same decision from the persisted settings, for callers that may not
    /// have them (the CLI when the preference domain cannot be opened). No
    /// store means no known answer, so nothing is written: fail closed.
    public static func mayReconcileUnattended(settings: SettingsStore?) -> Bool {
        guard let settings else { return false }
        return mayReconcileUnattended(
            optedOut: settings.providerSetupOptedOut,
            onboardingPending: settings.integrationConsentPending)
    }
}
