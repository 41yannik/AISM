import XCTest
import Persistence
@testable import AppKitUI

/// The four cases the panel E2E run has to answer, as a table rather than as
/// prose in a plan. Written as expectations so a run cannot quietly answer
/// three of four and read as complete, and so the resulting protocol can be
/// generated from a type that structurally cannot hold a window title, a path
/// or a session identifier.
final class PanelE2ECaseExpectationTests: XCTestCase {

    func testTerminalSuccessExpectsVerifiedAndSeen() {
        let expectation = PanelE2ECaseExpectation.terminalSuccess

        XCTAssertEqual(expectation.number, 1)
        XCTAssertEqual(expectation.outcome, .verified)
        XCTAssertEqual(expectation.failureClass, .noFailure)
        XCTAssertTrue(expectation.expectsSeen)
    }

    /// Two windows whose project names match. The run must refuse rather than
    /// pick, so there is no navigation entry at all and nothing becomes seen.
    func testSameNameExpectsNoEntryAndNoSeen() {
        let expectation = PanelE2ECaseExpectation.sameNameAmbiguity

        XCTAssertEqual(expectation.number, 2)
        XCTAssertNil(
            expectation.outcome,
            "an ambiguous target must not produce a navigation outcome at all")
        XCTAssertFalse(expectation.actionable)
        XCTAssertFalse(expectation.expectsSeen)
    }

    func testVanishedHostExpectsFailedAppGoneAndNoSeen() {
        let expectation = PanelE2ECaseExpectation.vanishedHost

        XCTAssertEqual(expectation.number, 3)
        XCTAssertEqual(expectation.outcome, .failed)
        XCTAssertEqual(expectation.failureClass, .appGone)
        XCTAssertFalse(expectation.expectsSeen)
    }

    /// A grant arriving is not a click. It must never move a window and never
    /// mark anything seen, so the case expects zero navigation entries.
    func testAccessibilityGrantChangeExpectsNoNavigationAtAll() {
        let expectation = PanelE2ECaseExpectation.accessibilityGrantChange

        XCTAssertEqual(expectation.number, 4)
        XCTAssertNil(expectation.outcome)
        XCTAssertEqual(expectation.expectedEntryCount, 0)
        XCTAssertFalse(expectation.expectsSeen)
    }

    /// The single rule that spans all four: nothing counts as seen unless the
    /// navigation verified. This is the property the whole run exists to check.
    func testNoCaseAllowsSeenWithoutVerifiedOutcome() {
        for expectation in PanelE2ECaseExpectation.required {
            if expectation.expectsSeen {
                XCTAssertEqual(
                    expectation.outcome, .verified,
                    "case \(expectation.number) expects seen without a verified outcome")
            }
        }
    }

    /// Cardinality, so a run cannot answer three cases and look finished.
    func testEveryRequiredCaseFromTaskFourIsPresent() {
        let required = PanelE2ECaseExpectation.required

        XCTAssertEqual(required.count, 4)
        XCTAssertEqual(required.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(Set(required.map(\.identifier)).count, 4, "identifiers must be distinct")
    }

    /// The type is also the source of the protocol, so it must not be able to
    /// carry content across the privacy boundary.
    func testIdentifiersCarryNoPathTitleOrSessionID() {
        for expectation in PanelE2ECaseExpectation.required {
            XCTAssertFalse(expectation.identifier.contains("/"), "no paths")
            XCTAssertFalse(expectation.identifier.contains("."), "no file names")
            XCTAssertFalse(expectation.identifier.contains(" "), "stable token, not prose")
        }
    }
}
