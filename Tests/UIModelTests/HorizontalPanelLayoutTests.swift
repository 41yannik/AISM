import XCTest
@testable import UIModel

/// The rail is sized to its content. It used to pad out to three slots, so two
/// sessions left a third of the window empty.
final class HorizontalPanelLayoutTests: XCTestCase {

    private func size(_ count: Int, max: CGFloat = 2_000) -> CGSize {
        HorizontalPanelLayout.size(sessionCount: count, maximumWidth: max)
    }

    /// Five dots fill the space below the packed header. Only the sixth
    /// lengthens the window; there is no reserved blank middle column.
    func testWidthFollowsTheDotsOnceTheyOutgrowTheHeader() {
        let five = size(5)
        let six = size(6)
        let fiveIdeal = max(
            HorizontalPanelLayout.width(forVisibleSlots: 5),
            HorizontalPanelLayout.headerMinimumWidth,
            HorizontalPanelLayout.absoluteMinimumWidth)
        let sixIdeal = max(
            HorizontalPanelLayout.width(forVisibleSlots: 6),
            HorizontalPanelLayout.headerMinimumWidth,
            HorizontalPanelLayout.absoluteMinimumWidth)
        XCTAssertEqual(five.width, fiveIdeal)
        XCTAssertEqual(six.width, sixIdeal)
        XCTAssertLessThan(five.width, six.width)
        XCTAssertEqual(five.width, HorizontalPanelLayout.headerMinimumWidth)
        XCTAssertEqual(
            six.width, HorizontalPanelLayout.width(forVisibleSlots: 6))
    }

    func testFewSessionsStillLeaveTheHeaderComplete() {
        let floor = max(
            HorizontalPanelLayout.headerMinimumWidth,
            HorizontalPanelLayout.absoluteMinimumWidth,
            HorizontalPanelLayout.width(forVisibleSlots: 1))
        for count in 1...3 {
            XCTAssertEqual(
                size(count).width, floor,
                "\(count) session(s) must not squeeze the header")
        }
    }

    /// With no sessions and nothing wrong, the panel is the rail with one
    /// slot: same width, same height. It used to be a 270x96 card around one
    /// line of text, almost twice the size of the rail it stood in for.
    func testNoSessionsIsAsSmallAsTheRailWithOneSession() {
        let idle = HorizontalPanelLayout.size(
            sessionCount: 0, maximumWidth: 2_000, emptyState: .noSessions)
        XCTAssertEqual(idle, size(1))
        XCTAssertEqual(idle.height, HorizontalPanelLayout.height)
        XCTAssertEqual(idle.width, HorizontalPanelLayout.headerMinimumWidth)
        XCTAssertEqual(idle, CGSize(width: 154, height: 52))
    }

    /// `nil` means no health cause; the panel draws it as `noSessions`.
    func testNoEmptyStateGivenIsTheIdleRail() {
        XCTAssertEqual(
            HorizontalPanelLayout.emptyStateSize(for: nil),
            HorizontalPanelLayout.emptyStateSize(for: .noSessions))
        XCTAssertEqual(size(0), HorizontalPanelLayout.emptyStateSize(for: .noSessions))
    }

    /// Exactly the title-only states get the rail's box; every state with a
    /// detail line or an action keeps the full card so its diagnosis is
    /// never clipped to fit a smaller window.
    func testOnlyTitleOnlyStatesUseTheRailBox() {
        let rail = CGSize(
            width: HorizontalPanelLayout.idleStateWidth,
            height: HorizontalPanelLayout.height)
        let card = CGSize(
            width: HorizontalPanelLayout.emptyStateCardWidth,
            height: HorizontalPanelLayout.emptyStateCardHeight)
        for kind in EmptyStateKind.all {
            XCTAssertEqual(
                HorizontalPanelLayout.emptyStateSize(for: kind),
                kind.isTitleOnly ? rail : card, "\(kind)")
        }
        XCTAssertEqual(EmptyStateKind.all.filter(\.isTitleOnly), [.noSessions])
    }

    /// A problem state keeps the card it had before the idle rail shrank.
    func testProblemStatesKeepTheFullCard() {
        for kind in EmptyStateKind.all where !kind.isTitleOnly {
            let sized = HorizontalPanelLayout.size(
                sessionCount: 0, maximumWidth: 2_000, emptyState: kind)
            XCTAssertEqual(sized, CGSize(width: 270, height: 96), "\(kind)")
        }
    }

    /// At zero sessions the empty state picks the box, so a health change
    /// without a session-count change must resize the panel.
    func testSwitchingEmptyStateAtZeroSessionsChangesTheSize() {
        let idle = HorizontalPanelLayout.size(
            sessionCount: 0, maximumWidth: 2_000, emptyState: .noSessions)
        let broken = HorizontalPanelLayout.size(
            sessionCount: 0, maximumWidth: 2_000, emptyState: .integrationBrokenTarget)
        XCTAssertNotEqual(idle, broken)
        XCTAssertLessThan(idle.width, broken.width)
        XCTAssertLessThan(idle.height, broken.height)
    }

    /// A narrow screen still clamps the card's width, never its height.
    func testEmptyStateWidthIsCappedByTheScreen() {
        let narrow = HorizontalPanelLayout.size(
            sessionCount: 0, maximumWidth: 200, emptyState: .hostDegraded)
        XCTAssertEqual(narrow.width, 200)
        XCTAssertEqual(narrow.height, HorizontalPanelLayout.emptyStateCardHeight)
    }

    /// Health is rendered in a separate accessory panel and cannot move the
    /// principal rail for a fixed session count.
    func testNoHealthCauseMovesAPopulatedRail() {
        let plain = HorizontalPanelLayout.size(sessionCount: 4, maximumWidth: 2_000)
        for kind in EmptyStateKind.all {
            let sized = HorizontalPanelLayout.size(
                sessionCount: 4, maximumWidth: 2_000, emptyState: kind)
            XCTAssertEqual(sized, plain, "\(kind) must not move a populated rail")
        }
    }

    func testAccessoryTrailsBelowWithoutChangingPrincipalFrame() {
        let principal = CGRect(x: 500, y: 400, width: 250, height: 52)
        let before = principal
        let accessory = PanelAccessoryLayout.frame(
            principalFrame: principal,
            accessorySize: CGSize(width: 540, height: 44),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))

        XCTAssertEqual(principal, before)
        XCTAssertEqual(accessory.maxX, principal.maxX)
        XCTAssertEqual(
            accessory.maxY,
            principal.minY - PanelAccessoryLayout.clearance)
    }

    func testAccessoryFlipsAboveAtTheScreenEdge() {
        let principal = CGRect(x: 20, y: 4, width: 250, height: 52)
        let accessory = PanelAccessoryLayout.frame(
            principalFrame: principal,
            accessorySize: CGSize(width: 540, height: 44),
            visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 600))

        XCTAssertEqual(accessory.minY, principal.maxY + PanelAccessoryLayout.clearance)
        XCTAssertGreaterThanOrEqual(accessory.minX, 0)
        XCTAssertLessThanOrEqual(accessory.maxX, 800)
    }

    /// One height for every count of sessions: the rail does not grow
    /// vertically with the list.
    func testHeightIsTheSameForEveryCount() {
        for count in 1...9 {
            XCTAssertEqual(size(count).height, HorizontalPanelLayout.height, "\(count)")
        }
    }

    /// A problem card shows a title over a detail line instead of dots, and
    /// that does not fit into the 22 points a dot row occupies.
    func testTheEmptyStateCardIsTallerThanTheRail() {
        XCTAssertGreaterThan(
            HorizontalPanelLayout.emptyStateCardHeight,
            HorizontalPanelLayout.height)
    }

    /// Auto-size grows with slots up to the visible-slot cap; beyond that the
    /// ideal width stays put (rail scrolls). Manual max remains large.
    func testWidthKeepsGrowingSoEverySessionHasAVisibleSignal() {
        let eight = size(HorizontalPanelLayout.referenceSessionCount)
        let eleven = size(HorizontalPanelLayout.referenceSessionCount + 3)
        XCTAssertGreaterThan(eleven.width, eight.width)
        XCTAssertEqual(
            eleven.width,
            HorizontalPanelLayout.width(
                forVisibleSlots: HorizontalPanelLayout.referenceSessionCount + 3))

        let atCap = size(HorizontalPanelLayout.overviewMaxVisibleSlots)
        let beyond = size(HorizontalPanelLayout.overviewMaxVisibleSlots + 8)
        XCTAssertEqual(atCap.width, beyond.width)
        XCTAssertEqual(
            atCap.width,
            HorizontalPanelLayout.width(
                forVisibleSlots: HorizontalPanelLayout.overviewMaxVisibleSlots))
    }

    /// Available screen width still clamps the ideal size.
    func testWidthIsCappedByTheAvailableScreenWidth() {
        XCTAssertEqual(size(8, max: 150).width, 150)
        XCTAssertLessThan(size(8, max: 4_000).width, 4_000)
    }

    func testUserMaximumMatchesOverviewCapAndLocksHeight() {
        XCTAssertEqual(
            HorizontalPanelLayout.userMaximumSize.width,
            HorizontalPanelLayout.overviewMaxWidth)
        XCTAssertEqual(
            HorizontalPanelLayout.userMaximumSize.height,
            HorizontalPanelLayout.emptyStateCardHeight)
        XCTAssertLessThan(HorizontalPanelLayout.userMaximumSize.height, 200)
    }

    func testUserMinimumHeightMatchesRailOrEmpty() {
        let withSessions = HorizontalPanelLayout.userMinimumSize(sessionCount: 3)
        XCTAssertEqual(withSessions.height, HorizontalPanelLayout.height)
        let idle = HorizontalPanelLayout.userMinimumSize(sessionCount: 0)
        XCTAssertEqual(
            idle.height, HorizontalPanelLayout.height,
            "no sessions must not force the card's height")
        let broken = HorizontalPanelLayout.userMinimumSize(
            sessionCount: 0, emptyState: .hooksMissing)
        XCTAssertEqual(broken.height, HorizontalPanelLayout.emptyStateCardHeight)
    }

    func testUserMinimumWidthKeepsHeaderIconTitleAndOneSignal() {
        let floor = HorizontalPanelLayout.userMinimumSize(sessionCount: 1)
        XCTAssertGreaterThanOrEqual(floor.width, HorizontalPanelLayout.headerMinimumWidth)
        XCTAssertGreaterThanOrEqual(floor.width, HorizontalPanelLayout.absoluteMinimumWidth)
        XCTAssertGreaterThanOrEqual(floor.width, HorizontalPanelLayout.width(forVisibleSlots: 1))
    }

    func testIdealWidthStopsGrowingAfterVisibleSlotCap() {
        let size = HorizontalPanelLayout.size(sessionCount: 40, maximumWidth: 4000)
        let ideal = max(
            HorizontalPanelLayout.width(
                forVisibleSlots: HorizontalPanelLayout.overviewMaxVisibleSlots),
            HorizontalPanelLayout.headerMinimumWidth,
            HorizontalPanelLayout.absoluteMinimumWidth)
        XCTAssertEqual(
            size.width,
            min(ideal, HorizontalPanelLayout.overviewMaxWidth))
        XCTAssertEqual(size.height, HorizontalPanelLayout.height)
    }

    /// Auto-fit never exceeds the soft overview width, even when the screen is wider.
    func testAutoSizeSoftCapsAtOverviewMaxWidth() {
        let wide = HorizontalPanelLayout.size(sessionCount: 40, maximumWidth: 4_000)
        XCTAssertLessThanOrEqual(wide.width, HorizontalPanelLayout.overviewMaxWidth)
        let empty = HorizontalPanelLayout.size(sessionCount: 0, maximumWidth: 4_000)
        XCTAssertLessThanOrEqual(empty.width, HorizontalPanelLayout.overviewMaxWidth)
        // Content size is locked to the same overview cap; no free-drag beyond it.
        XCTAssertEqual(
            HorizontalPanelLayout.userMaximumSize.width,
            HorizontalPanelLayout.overviewMaxWidth)
    }

    func testHeaderMinimumWidthIsTitleAndControls() {
        // 199 until 2026-09-23; the usage button (16 pt plus one item spacing)
        // added 24. The short title "AISM" (2026-10-01) took 69 off.
        XCTAssertEqual(HorizontalPanelLayout.headerMinimumWidth, 154)
        XCTAssertEqual(
            HorizontalPanelLayout.headerMinimumWidth,
            HorizontalPanelLayout.absoluteMinimumWidth)
        XCTAssertEqual(
            HorizontalPanelLayout.headerItemSpacing,
            HorizontalPanelLayout.slotSpacing * 2)
    }
}

/// The panel is no longer resizable, so `userSized` is always written false.
/// What still has to hold is that a position file from either side of that
/// change stays readable, in both directions: a user who downgrades must not
/// find their panel back at the screen centre.
final class PanelPositionPersistenceTests: XCTestCase {

    /// Written by the version that still had a hand-picked size.
    func testPositionWrittenWhileResizableStillLoads() throws {
        let legacy = Data(
            """
            {"screenUUID":"screen-1","frame":[[10,20],[600,120]],"userSized":true}
            """.utf8)
        let decoded = try JSONDecoder().decode(PanelPosition.self, from: legacy)
        XCTAssertEqual(decoded.screenUUID, "screen-1")
        XCTAssertEqual(decoded.frame.origin.x, 10)
        XCTAssertEqual(decoded.frame.size.width, 600)
    }

    /// And what this version writes must still carry the field, or the previous
    /// version's decoder loses the position entirely.
    func testWhatThisVersionWritesStillCarriesTheField() throws {
        let position = PanelPosition(
            screenUUID: "screen-1",
            frame: CGRect(x: 10, y: 20, width: 600, height: 120))
        let json =
            try JSONSerialization.jsonObject(
                with: try JSONEncoder().encode(position)) as? [String: Any]
        XCTAssertNotNil(json?["userSized"], "a downgrade decodes this key")
        XCTAssertEqual(json?["userSized"] as? Bool, false)
    }

    func testUserSizedFlagRoundTrips() throws {
        let position = PanelPosition(
            screenUUID: "screen-1",
            frame: CGRect(x: 10, y: 20, width: 600, height: 120),
            userSized: true)
        let decoded = try JSONDecoder().decode(
            PanelPosition.self, from: try JSONEncoder().encode(position))
        XCTAssertEqual(decoded, position)
        XCTAssertTrue(decoded.userSized)
    }

    /// A file written before the panel became resizable must still load.
    func testPositionWrittenBeforeResizingStillLoads() throws {
        let legacy = Data(
            """
            {"screenUUID":"screen-1","frame":[[10,20],[600,120]]}
            """.utf8)
        let decoded = try JSONDecoder().decode(PanelPosition.self, from: legacy)
        XCTAssertEqual(decoded.screenUUID, "screen-1")
        XCTAssertFalse(decoded.userSized, "an old file means the size was never chosen by hand")
    }

    /// Content floor promises "one chip and the header controls readable".
    /// Max height is the empty-state card (tallest we ship).
    func testContentSizeBoundsLeaveRoomForOneSessionAndTheControls() {
        let minimum = HorizontalPanelLayout.userMinimumSize(sessionCount: 1)
        XCTAssertGreaterThanOrEqual(
            minimum.height,
            HorizontalPanelLayout.height)
        XCTAssertGreaterThanOrEqual(
            minimum.width,
            HorizontalPanelLayout.slotWidth + HorizontalPanelLayout.horizontalPadding * 2)
        XCTAssertGreaterThan(
            HorizontalPanelLayout.userMaximumSize.width,
            minimum.width)
        XCTAssertGreaterThanOrEqual(
            HorizontalPanelLayout.userMaximumSize.height,
            minimum.height)
        XCTAssertEqual(
            HorizontalPanelLayout.userMaximumSize.height,
            HorizontalPanelLayout.emptyStateCardHeight)
        XCTAssertEqual(minimum.width, HorizontalPanelLayout.headerMinimumWidth)
    }

    /// Min width is chrome + one signal, independent of how many sessions exist
    /// (extra signals scroll inside). It must not collapse with count.
    func testContentFloorIsStableAcrossSessionCounts() {
        let one = HorizontalPanelLayout.userMinimumSize(sessionCount: 1).width
        for count in 1...24 {
            let floor = HorizontalPanelLayout.userMinimumSize(sessionCount: count)
            XCTAssertEqual(floor.width, one, "\(count) sessions")
            XCTAssertGreaterThanOrEqual(floor.width, HorizontalPanelLayout.absoluteMinimumWidth)
            XCTAssertGreaterThanOrEqual(floor.width, HorizontalPanelLayout.headerMinimumWidth)
        }
    }

    /// Every empty state's floor holds its whole box: a floor at rail height
    /// clipped a problem card's message in half, and a floor without a slot
    /// let the window shrink to a bare title bar. The floor promises title,
    /// controls and at least one signal, whatever the session count.
    func testEmptyStateFloorKeepsTheWholeMessageAndASignal() {
        for kind in EmptyStateKind.all {
            let floor = HorizontalPanelLayout.userMinimumSize(
                sessionCount: 0, emptyState: kind)
            XCTAssertGreaterThanOrEqual(
                floor.height, HorizontalPanelLayout.emptyStateSize(for: kind).height,
                "\(kind) must not be clipped vertically")
            XCTAssertGreaterThanOrEqual(
                floor.width, HorizontalPanelLayout.headerMinimumWidth,
                "title, gear and close must fit")
            XCTAssertGreaterThanOrEqual(
                floor.width,
                HorizontalPanelLayout.slotWidth + HorizontalPanelLayout.horizontalPadding * 2,
                "at least one signal must fit")
        }
    }

    /// Two signals are shorter than many: length tracks the signal count.
    func testWidthGrowsWithSignalCountUntilOverviewCap() {
        let two = HorizontalPanelLayout.size(sessionCount: 2, maximumWidth: 4_000).width
        let eight = HorizontalPanelLayout.size(sessionCount: 8, maximumWidth: 4_000).width
        let many = HorizontalPanelLayout.size(sessionCount: 40, maximumWidth: 4_000).width
        XCTAssertLessThan(two, eight)
        XCTAssertLessThanOrEqual(eight, many)
        XCTAssertLessThanOrEqual(many, HorizontalPanelLayout.overviewMaxWidth)
    }
}

/// However far the window is dragged down, three things stay: a name for it,
/// the signals and the close control.
final class SmallestPanelTests: XCTestCase {

    func testTheFloorHoldsTheShortTitleTheCloseControlAndASignal() {
        let floor = HorizontalPanelLayout.userMinimumSize(sessionCount: 1)
        XCTAssertGreaterThanOrEqual(
            floor.width, HorizontalPanelLayout.compactHeaderWidth,
            "the short title and the close control must fit")
        XCTAssertGreaterThanOrEqual(
            floor.width,
            HorizontalPanelLayout.slotWidth + HorizontalPanelLayout.horizontalPadding * 2,
            "at least one signal must fit")
        XCTAssertGreaterThanOrEqual(
            floor.height, HorizontalPanelLayout.height,
            "the header and the dot row must both fit")
    }

    /// The rail exists to show signals, so a dot may not cost more height than
    /// the header that labels the window.
    func testTheDotRowIsNotTallerThanTheHeader() {
        XCTAssertLessThanOrEqual(
            HorizontalPanelLayout.chipHeight,
            HorizontalPanelLayout.headerHeight)
    }

    /// Padding was the largest single part of the old panel: 18 points of it
    /// around a 30-point row. Whatever is not header or dots stays small.
    func testVerticalPaddingIsSmallComparedToTheContent() {
        let padding =
            HorizontalPanelLayout.height
            - HorizontalPanelLayout.headerHeight - HorizontalPanelLayout.chipHeight
        XCTAssertLessThanOrEqual(padding, 8)
        XCTAssertGreaterThan(padding, 0, "the dots still need to clear the bottom edge")
    }

    /// A slot holds a dot, not a dot and a name.
    func testASlotIsJustWideEnoughForItsSignal() {
        XCTAssertLessThanOrEqual(HorizontalPanelLayout.slotWidth, 28)
    }
}
