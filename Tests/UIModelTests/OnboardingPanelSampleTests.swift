import XCTest
import DomainCore
@testable import UIModel

/// The welcome page's miniature shows made-up sessions only.
final class OnboardingPanelSampleTests: XCTestCase {
    func testSampleRowsAreTheFourGenericSessions() {
        let rows = OnboardingPanelSample.rows
        XCTAssertEqual(rows.map(\.name), ["web-app", "api", "docs", "scripts"])
        XCTAssertEqual(rows.map(\.signalState), [.working, .needsInput, .finished, .uncertain])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "ids must be unique")
    }

    /// Only vouched states look live; the unclear one is grey (STATE-001).
    func testOnlyTheUnclearSampleIsUnvouched() {
        for row in OnboardingPanelSample.rows {
            XCTAssertEqual(
                row.confidence, row.signalState == .uncertain ? .unknown : .exact,
                row.name)
        }
    }

    func testHoverCardBelongsToTheHoveredRow() {
        let row = OnboardingPanelSample.hoveredRow
        let lines = Dictionary(
            uniqueKeysWithValues:
                OnboardingPanelSample.hoverDetail.lines.map { ($0.label, $0.value) })
        XCTAssertEqual(lines["Projekt"], row.name)
        XCTAssertEqual(lines["Status"], row.activityLabel)
        XCTAssertEqual(lines["Status seit"], row.durationText)
    }

    func testSampleCarriesNoPathOrUserData() {
        let rows = OnboardingPanelSample.rows
        var values = rows.flatMap {
            [
                $0.name, $0.activityLabel, $0.accessibilityLabel,
                $0.sessionHint ?? "", $0.windowLabel,
            ]
        }
        values += OnboardingPanelSample.hoverDetail.lines.map(\.value)
        for value in values {
            XCTAssertFalse(value.contains("/"), value)
            XCTAssertFalse(value.contains("~"), value)
            XCTAssertFalse(value.contains(NSUserName()), value)
        }
    }
}
