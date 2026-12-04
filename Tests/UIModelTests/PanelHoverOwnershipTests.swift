import XCTest
import UIModel

final class PanelHoverOwnershipTests: XCTestCase {
    private let a1 = HoverSourceID()
    private let a2 = HoverSourceID()
    private let b1 = HoverSourceID()

    private func reduce(_ current: HoverOwnership?, _ events: HoverOwnershipEvent...) -> HoverOwnership? {
        events.reduce(current) { PanelHoverOwnershipReducer.reduce($0, $1) }
    }

    func testEnterMakesRowActive() {
        XCTAssertEqual(
            reduce(nil, .entered(rowID: "A", sourceID: a1)),
            HoverOwnership(rowID: "A", sourceID: a1))
    }

    func testSameRowReplacementIgnoresLateTeardownFromTheOldView() {
        let owner = reduce(
            nil,
            .entered(rowID: "A", sourceID: a1),
            .entered(rowID: "A", sourceID: a2),
            .exited(rowID: "A", sourceID: a1),
            .removed(rowID: "A", sourceID: a1))
        XCTAssertEqual(owner, HoverOwnership(rowID: "A", sourceID: a2))
    }

    func testExitFromTheOwningViewClearsOwnership() {
        XCTAssertNil(
            reduce(
                nil,
                .entered(rowID: "A", sourceID: a1),
                .exited(rowID: "A", sourceID: a1)))
        XCTAssertNil(
            reduce(
                nil,
                .entered(rowID: "A", sourceID: a1),
                .removed(rowID: "A", sourceID: a1)))
    }

    func testAdjacentEnterWinsAndStaleNeighborExitKeepsLatestRow() {
        let owner = reduce(
            nil,
            .entered(rowID: "A", sourceID: a1),
            .entered(rowID: "B", sourceID: b1),
            .exited(rowID: "A", sourceID: a1))
        XCTAssertEqual(owner, HoverOwnership(rowID: "B", sourceID: b1))
    }

    func testUnknownExitDoesNotChangeOwner() {
        let owner = HoverOwnership(rowID: "B", sourceID: b1)
        XCTAssertEqual(reduce(owner, .exited(rowID: "unknown", sourceID: a1)), owner)
        XCTAssertEqual(
            reduce(owner, .exited(rowID: "B", sourceID: a1)), owner,
            "same row but a different view instance must not release")
    }

    func testClearReleasesUnconditionally() {
        XCTAssertNil(reduce(HoverOwnership(rowID: "B", sourceID: b1), .clear))
        XCTAssertNil(reduce(nil, .clear))
    }

    func testRowsRefreshDropsOwnershipForDisappearedRow() {
        let owner = HoverOwnership(rowID: "removed", sourceID: a1)
        XCTAssertNil(PanelHoverOwnershipReducer.retained(owner, availableRowIDs: ["A", "B"]))
        let kept = HoverOwnership(rowID: "B", sourceID: b1)
        XCTAssertEqual(PanelHoverOwnershipReducer.retained(kept, availableRowIDs: ["A", "B"]), kept)
        XCTAssertNil(PanelHoverOwnershipReducer.retained(nil, availableRowIDs: ["A"]))
    }

    func testStructurallyNonNavigableRowCanOwnHover() {
        // Ownership only needs a row and a view; there is no navigation gate.
        XCTAssertEqual(
            reduce(nil, .entered(rowID: "structural-subagent", sourceID: a1))?.rowID,
            "structural-subagent")
    }

    func testSourceIDsAreUniquePerCall() {
        let ids = (0..<1000).map { _ in HoverSourceID() }
        XCTAssertEqual(Set(ids).count, ids.count)
    }
}
