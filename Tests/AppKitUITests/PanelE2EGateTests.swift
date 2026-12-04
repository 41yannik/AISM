import XCTest
@testable import AppKitUI

/// The panel E2E acceptance run has to keep two things apart that look alike
/// from the outside: "this machine could not host the test" and "the product
/// did the wrong thing".
///
/// The distinction is not cosmetic. The R4 status note records the last run as
/// skipped because a foreign instance held the bundle identifier, and a skip
/// that quietly reads as a pass is exactly how an unexecuted matrix row starts
/// looking finished. Core rule 1 applies to the evidence about the product just
/// as it applies to the product's own claims.
final class PanelE2EGateTests: XCTestCase {

    func testMissingAccessibilityGrantIsEnvironmentSkip() {
        let verdict = PanelE2EGate.evaluate(
            preconditions: .init(
                optInFlagSet: true,
                accessibilityGranted: false,
                bundlePresent: true,
                signatureValid: true,
                executablePresent: true,
                terminalAutomationAllowed: true,
                socketPublished: true))

        XCTAssertEqual(verdict, .skip(reason: .accessibilityNotGranted))
    }

    func testMissingOptInFlagIsEnvironmentSkip() {
        let verdict = PanelE2EGate.evaluate(
            preconditions: .init(
                optInFlagSet: false,
                accessibilityGranted: true,
                bundlePresent: true,
                signatureValid: true,
                executablePresent: true,
                terminalAutomationAllowed: true,
                socketPublished: true))

        XCTAssertEqual(verdict, .skip(reason: .notOptedIn))
    }

    /// An invalid signature is not a missing environment: the bundle under test
    /// is there and it is wrong. Treating it as a skip would hide a real defect
    /// behind "could not run here".
    func testInvalidSignatureIsAFailureNotASkip() {
        let verdict = PanelE2EGate.evaluate(
            preconditions: .init(
                optInFlagSet: true,
                accessibilityGranted: true,
                bundlePresent: true,
                signatureValid: false,
                executablePresent: true,
                terminalAutomationAllowed: true,
                socketPublished: true))

        XCTAssertEqual(verdict, .fail(reason: .signatureInvalid))
    }

    func testAllPreconditionsMetProceedsToTheProductPhase() {
        XCTAssertEqual(PanelE2EGate.evaluate(preconditions: .satisfied), .proceed)
    }

    /// Once the environment is proven, nothing may skip any more. A missing
    /// session row at this point is a product failure, not a quiet machine.
    func testMissingSessionRowAfterPreconditionsIsProductFailure() {
        let verdict = PanelE2EGate.evaluate(
            product: .init(
                unseenSessionCreated: true,
                statusItemPressable: true,
                panelRowPresent: false,
                outcome: .verified,
                markedSeen: true))

        XCTAssertEqual(verdict, .fail(reason: .panelRowMissing))
    }

    func testUnverifiedNavigationMustNotMarkTheSessionSeen() {
        let verdict = PanelE2EGate.evaluate(
            product: .init(
                unseenSessionCreated: true,
                statusItemPressable: true,
                panelRowPresent: true,
                outcome: .refused,
                markedSeen: true))

        XCTAssertEqual(verdict, .fail(reason: .seenWithoutVerifiedNavigation))
    }

    func testVerifiedNavigationThatMarksSeenPasses() {
        let verdict = PanelE2EGate.evaluate(
            product: .init(
                unseenSessionCreated: true,
                statusItemPressable: true,
                panelRowPresent: true,
                outcome: .verified,
                markedSeen: true))

        XCTAssertEqual(verdict, .pass)
    }

    /// A refusal is a legitimate product outcome as long as it does not claim
    /// the session was seen. The gate must not demand a successful jump.
    func testRefusalWithoutSeenIsAPass() {
        let verdict = PanelE2EGate.evaluate(
            product: .init(
                unseenSessionCreated: true,
                statusItemPressable: true,
                panelRowPresent: true,
                outcome: .refused,
                markedSeen: false))

        XCTAssertEqual(verdict, .pass)
    }

    /// The property the whole type exists for.
    func testSkipIsNeverClassifiedAsPass() {
        for reason in PanelE2EGate.SkipReason.allCases {
            let verdict = PanelE2EGate.Verdict.skip(reason: reason)
            XCTAssertFalse(verdict.countsAsAcceptance, "\(reason) must not count as acceptance")
            XCTAssertNotEqual(verdict, .pass)
        }
        XCTAssertTrue(PanelE2EGate.Verdict.pass.countsAsAcceptance)
        XCTAssertFalse(PanelE2EGate.Verdict.fail(reason: .panelRowMissing).countsAsAcceptance)
        XCTAssertFalse(PanelE2EGate.Verdict.proceed.countsAsAcceptance)
    }

    /// A foreign instance is the exact case that skipped the last recorded run.
    /// It is an environment problem, but it has to be named in the record
    /// rather than blending into "skipped".
    func testForeignInstanceIsRecordedButNotAnEnvironmentSkip() {
        let verdict = PanelE2EGate.evaluate(foreignInstanceCount: 1, harnessOwnsInstance: false)

        XCTAssertEqual(verdict, .skip(reason: .foreignInstancePresent))
        XCTAssertFalse(verdict.countsAsAcceptance)
    }

    /// Coexistence is allowed only when the harness can prove the observation
    /// concerned its own instance. Otherwise a green run is ambiguous evidence
    /// presented as exact acceptance.
    func testCoexistenceIsOnlyAllowedWhenTheHarnessOwnsItsInstance() {
        XCTAssertEqual(
            PanelE2EGate.evaluate(foreignInstanceCount: 1, harnessOwnsInstance: true),
            .proceed)
        XCTAssertEqual(
            PanelE2EGate.evaluate(foreignInstanceCount: 0, harnessOwnsInstance: true),
            .proceed)
    }
}
