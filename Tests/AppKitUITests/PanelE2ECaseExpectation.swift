import Foundation
import Persistence

/// The four cases the panel E2E acceptance run has to answer, as data.
///
/// Two reasons this is a type rather than a checklist in a plan. A run cannot
/// answer three of four and read as complete, because the cardinality is
/// asserted. And the protocol can be generated from this table, which
/// structurally cannot hold a window title, a path or a session identifier:
/// what it carries is a number, a stable token and the expected classes.
struct PanelE2ECaseExpectation: Equatable {

    let number: Int
    /// Stable, contentless token. Used in the protocol instead of prose.
    let identifier: String
    /// The outcome the case must produce, or nil when it must produce none.
    let outcome: NavigationOutcomeKind?
    let failureClass: NavigationFailureClass
    /// How many navigation entries the case may leave behind.
    let expectedEntryCount: Int
    /// Whether a target exists that the user could act on at all.
    let actionable: Bool
    /// Whether the session ends up marked seen. Only ever true together with a
    /// verified outcome; the test suite asserts that across all cases.
    let expectsSeen: Bool

    /// A verified jump on a host that resolves cleanly.
    static let terminalSuccess = PanelE2ECaseExpectation(
        number: 1,
        identifier: "terminal-success",
        outcome: .verified,
        failureClass: .noFailure,
        expectedEntryCount: 1,
        actionable: true,
        expectsSeen: true)

    /// Two windows whose project names match. Refusing is the correct product
    /// behaviour, so there is no outcome to record and nothing becomes seen.
    static let sameNameAmbiguity = PanelE2ECaseExpectation(
        number: 2,
        identifier: "same-name-ambiguity",
        outcome: nil,
        failureClass: .noResolution,
        expectedEntryCount: 0,
        actionable: false,
        expectsSeen: false)

    /// The host disappeared between resolution and actuation.
    static let vanishedHost = PanelE2ECaseExpectation(
        number: 3,
        identifier: "vanished-host",
        outcome: .failed,
        failureClass: .appGone,
        expectedEntryCount: 1,
        actionable: true,
        expectsSeen: false)

    /// A grant arriving is not a click: it must move no window and mark nothing
    /// seen, so the case expects no navigation entry at all.
    static let accessibilityGrantChange = PanelE2ECaseExpectation(
        number: 4,
        identifier: "ax-grant-change",
        outcome: nil,
        failureClass: .noFailure,
        expectedEntryCount: 0,
        actionable: false,
        expectsSeen: false)

    static let required: [PanelE2ECaseExpectation] = [
        terminalSuccess, sameNameAmbiguity, vanishedHost, accessibilityGrantChange,
    ]
}
