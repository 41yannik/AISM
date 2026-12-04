import Foundation

/// Decides what a panel E2E acceptance run is allowed to conclude.
///
/// Two phases that must not blend into each other:
///
/// - **preconditions** describe the machine. They may skip, because a machine
///   without an Accessibility grant genuinely cannot host the test.
/// - **product** describes the app. Once the environment is proven, nothing
///   skips any more: the run either passes or fails.
///
/// The reason this is a type rather than a handful of `XCTSkipUnless` calls is
/// that a skip which reads as a pass is how an unexecuted matrix row starts
/// looking finished. `countsAsAcceptance` is true for exactly one verdict, and
/// the caller has to ask for it. Core rule 1, applied to the evidence about the
/// product rather than to the product's own claims.
///
/// Pure by design: no AppKit, no XCTest, no I/O. The caller observes the world
/// and hands in what it saw.
enum PanelE2EGate {

    enum SkipReason: String, CaseIterable, Equatable {
        case notOptedIn
        case accessibilityNotGranted
        case bundleMissing
        case executableMissing
        case terminalAutomationDenied
        case socketNotPublished
        /// Another instance with the same bundle identifier is running and the
        /// harness cannot prove which one it observed.
        case foreignInstancePresent
    }

    enum FailureReason: String, Equatable {
        /// The bundle is present and wrong. Not a missing environment.
        case signatureInvalid
        case sessionNotCreated
        case statusItemNotPressable
        case panelRowMissing
        /// Navigation did not verify, yet the session was marked seen. The
        /// single most important thing this run exists to catch.
        case seenWithoutVerifiedNavigation
    }

    enum Verdict: Equatable {
        /// Environment is fine; continue to the next phase.
        case proceed
        case skip(reason: SkipReason)
        case fail(reason: FailureReason)
        case pass

        /// Only a pass is acceptance. Asking this instead of `!= .fail` is what
        /// keeps a skip from being read as a green matrix row.
        var countsAsAcceptance: Bool { self == .pass }
    }

    struct Preconditions: Equatable {
        var optInFlagSet: Bool
        var accessibilityGranted: Bool
        var bundlePresent: Bool
        var signatureValid: Bool
        var executablePresent: Bool
        var terminalAutomationAllowed: Bool
        var socketPublished: Bool

        static let satisfied = Preconditions(
            optInFlagSet: true,
            accessibilityGranted: true,
            bundlePresent: true,
            signatureValid: true,
            executablePresent: true,
            terminalAutomationAllowed: true,
            socketPublished: true)
    }

    struct ProductObservations: Equatable {
        var unseenSessionCreated: Bool
        var statusItemPressable: Bool
        var panelRowPresent: Bool
        var outcome: Outcome
        var markedSeen: Bool

        /// Mirrors `NavigationOutcomeKind` without importing Persistence into
        /// the harness; the caller maps between them.
        enum Outcome: String, Equatable {
            case verified
            case refused
            case failed
        }
    }

    /// Order matters: the opt-in flag comes first because a machine that never
    /// agreed to run this should not be told about its missing grants.
    static func evaluate(preconditions: Preconditions) -> Verdict {
        guard preconditions.optInFlagSet else { return .skip(reason: .notOptedIn) }
        guard preconditions.bundlePresent else { return .skip(reason: .bundleMissing) }
        // Checked before the remaining environment: a present but wrongly signed
        // bundle is a finding, and skipping past it would bury it.
        guard preconditions.signatureValid else { return .fail(reason: .signatureInvalid) }
        guard preconditions.executablePresent else { return .skip(reason: .executableMissing) }
        guard preconditions.accessibilityGranted else {
            return .skip(reason: .accessibilityNotGranted)
        }
        guard preconditions.terminalAutomationAllowed else {
            return .skip(reason: .terminalAutomationDenied)
        }
        guard preconditions.socketPublished else { return .skip(reason: .socketNotPublished) }
        return .proceed
    }

    /// Coexistence with a foreign instance is allowed only when the harness can
    /// prove the observation concerned its own instance. Without that proof a
    /// green run is ambiguous evidence dressed up as exact acceptance.
    static func evaluate(foreignInstanceCount: Int, harnessOwnsInstance: Bool) -> Verdict {
        if harnessOwnsInstance { return .proceed }
        return foreignInstanceCount > 0 ? .skip(reason: .foreignInstancePresent) : .proceed
    }

    /// No branch here may skip. The environment was proven before this phase.
    static func evaluate(product: ProductObservations) -> Verdict {
        guard product.unseenSessionCreated else { return .fail(reason: .sessionNotCreated) }
        guard product.statusItemPressable else { return .fail(reason: .statusItemNotPressable) }
        guard product.panelRowPresent else { return .fail(reason: .panelRowMissing) }
        // A refusal is a legitimate outcome; claiming the user saw the session
        // without a verified jump is not.
        if product.markedSeen, product.outcome != .verified {
            return .fail(reason: .seenWithoutVerifiedNavigation)
        }
        return .pass
    }
}
