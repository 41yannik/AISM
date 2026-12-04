import XCTest
import DomainCore
@testable import UIModel

final class ActivityLabelTests: XCTestCase {
    func testShortLabels() {
        XCTAssertEqual(ActivityLabel.short(.working), "arbeitet")
        XCTAssertEqual(ActivityLabel.short(.needsInput(.permission)), "braucht Freigabe")
        XCTAssertEqual(ActivityLabel.short(.needsInput(.question)), "braucht Antwort")
        XCTAssertEqual(ActivityLabel.short(.needsInput(.elicitation)), "braucht Eingabe")
        XCTAssertEqual(ActivityLabel.short(.needsInput(.sessionLimit)), "Limit erreicht")
        XCTAssertEqual(ActivityLabel.short(.needsInput(.interrupted)), "unterbrochen")
        XCTAssertEqual(ActivityLabel.short(.turnFinished), "fertig")
        XCTAssertEqual(ActivityLabel.short(.idle), "bereit")
        XCTAssertEqual(ActivityLabel.short(.error), "Fehler")
        XCTAssertEqual(ActivityLabel.short(.unknown), "unklar")
    }

    /// "inaktiv" is a projection label, not an activity: it must not collide
    /// with idle's "bereit", which claims readiness right now rather than a
    /// stretch of it.
    func testInactiveLabelIsDistinctFromEveryActivityLabel() {
        XCTAssertEqual(ActivityLabel.inactive, "inaktiv")
        let activities: [ActivityState] = [
            .working, .needsInput(.permission), .needsInput(.question),
            .needsInput(.elicitation), .needsInput(.sessionLimit), .needsInput(.interrupted),
            .turnFinished, .idle, .error, .unknown,
        ]
        for activity in activities {
            XCTAssertNotEqual(ActivityLabel.short(activity), ActivityLabel.inactive, "\(activity)")
        }
        XCTAssertEqual(SessionBoardLabels.status(.inactive), ActivityLabel.inactive)
    }

    /// "Hintergrundarbeit" is a projection label like "inaktiv": it must
    /// not collide with working's "arbeitet", which claims the main turn runs.
    func testBackgroundActiveLabelIsDistinctFromEveryActivityLabel() {
        XCTAssertEqual(ActivityLabel.backgroundActive, "Hintergrundarbeit")
        let activities: [ActivityState] = [
            .working, .needsInput(.permission), .needsInput(.question),
            .needsInput(.elicitation), .needsInput(.sessionLimit), .needsInput(.interrupted),
            .turnFinished, .idle, .error, .unknown,
        ]
        for activity in activities {
            XCTAssertNotEqual(
                ActivityLabel.short(activity),
                ActivityLabel.backgroundActive, "\(activity)")
        }
        XCTAssertNotEqual(ActivityLabel.backgroundActive, ActivityLabel.inactive)
    }

    func testCategoryForStatusSummary() {
        XCTAssertEqual(ActivityLabel.category(.working, attention: .seen), "arbeiten")
        XCTAssertEqual(ActivityLabel.category(.needsInput(.permission), attention: .unseen), "braucht Eingabe")
        XCTAssertEqual(ActivityLabel.category(.turnFinished, attention: .unseen), "fertig")
        XCTAssertEqual(ActivityLabel.category(.error, attention: .unseen), "Fehler")
        // Categories not shown in the status counter return nil.
        XCTAssertNil(ActivityLabel.category(.idle, attention: .seen))
        XCTAssertEqual(ActivityLabel.category(.turnFinished, attention: .seen), "fertig")
        XCTAssertNil(ActivityLabel.category(.unknown, attention: .seen))
    }
}
