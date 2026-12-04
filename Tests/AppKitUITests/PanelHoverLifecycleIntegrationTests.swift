import AppKit
import SwiftUI
import XCTest
import UIModel
@testable import AppKitUI

/// The composed compact-rail hover path: real `TrackingView`s inside a real
/// rail panel, the real `HoverCardCoordinator` and the real
/// `SessionInfoWindow`, observed through the WindowServer.
///
/// Each scenario pins one of the B13 mechanisms named in
/// docs/superpowers/plans/2026-09-03-hover-lifecycle-and-visible-card-fix.md.
/// Only geometry and row identifiers are asserted; no session content is
/// logged.
@MainActor
final class PanelHoverLifecycleIntegrationTests: XCTestCase {

    private static let railWidth: CGFloat = 240
    /// The card no longer follows the rail: it has its own fixed width.
    private static let cardWidth: CGFloat = HorizontalPanelLayout.hoverCardWidth
    private static let clearance = SessionInfoPlacement.clearance

    final class PointerBox {
        var point = NSPoint(x: -100, y: -100)
    }

    /// Scripted rail, rows and pointer around the production coordinator.
    @MainActor
    final class Harness {
        let rail: NSPanel
        let pointer = PointerBox()
        var rows: [SessionRowModel]
        var isRailAnimating = false
        var overlayBlocksCard = false
        let coordinator: HoverCardCoordinator
        /// Keeps the indirection alive for the coordinator's closures.
        private let box: HarnessBox
        private(set) var views: [SessionChipHoverView.TrackingView] = []

        static let slotA = NSRect(x: 10, y: 15, width: 22, height: 22)
        static let slotB = NSRect(x: 36, y: 15, width: 22, height: 22)

        /// Builds the coordinator with closures that read this harness. Split
        /// from `init` because the closures need `self`.
        static func make(railFrame: NSRect, rows: [SessionRowModel]) -> Harness {
            let box = HarnessBox()
            let harness = Harness(railFrame: railFrame, rows: rows, box: box)
            box.harness = harness
            return harness
        }

        final class HarnessBox { weak var harness: Harness? }

        private init(railFrame: NSRect, rows: [SessionRowModel], box: HarnessBox) {
            self.rows = rows
            self.box = box
            rail = NSPanel(
                contentRect: railFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            rail.isReleasedWhenClosed = false
            rail.level = .floating
            // Production rail behavior (`PanelController.collectionBehavior`):
            // the WindowServer reports all-Spaces windows with the current
            // Space's horizontal offset, so rail and card must be sampled in
            // the same coordinate space.
            rail.collectionBehavior = PanelController.collectionBehavior(for: .overlay)
            rail.contentView = NSView(frame: NSRect(origin: .zero, size: railFrame.size))
            coordinator = HoverCardCoordinator(
                environment: .init(
                    railFrame: { [unowned box] in box.harness?.rail.frame ?? .zero },
                    rows: { [unowned box] in box.harness?.rows ?? [] },
                    presentationMode: { .compact },
                    isPanelShown: { true },
                    overlayBlocksCard: { [unowned box] in box.harness?.overlayBlocksCard ?? false },
                    isRailAnimating: { [unowned box] in box.harness?.isRailAnimating ?? false }))
            rail.orderFrontRegardless()
        }

        @discardableResult
        func addTrackingView(for row: SessionRowModel, slot: NSRect)
            -> SessionChipHoverView.TrackingView
        {
            let view = SessionChipHoverView.TrackingView(frame: slot)
            view.pointerLocation = { [pointer] _ in pointer.point }
            view.onHover = { [weak self, row] sourceID, inside in
                self?.coordinator.handleHover(row: row, sourceID: sourceID, isInside: inside)
            }
            rail.contentView?.addSubview(view)
            views.append(view)
            return view
        }

        func movePointer(into slot: NSRect) {
            pointer.point = NSPoint(x: slot.midX, y: slot.midY)
        }

        func movePointerAway() {
            pointer.point = NSPoint(x: -100, y: -100)
        }

        func enter(_ view: SessionChipHoverView.TrackingView, slot: NSRect) throws {
            movePointer(into: slot)
            view.mouseEntered(with: try Self.event())
        }

        func exit(_ view: SessionChipHoverView.TrackingView) throws {
            movePointerAway()
            view.mouseExited(with: try Self.event())
        }

        func tearDown() {
            coordinator.close()
            rail.orderOut(nil)
        }

        var excludedWindows: Set<Int> { [rail.windowNumber] }

        static func event() throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        }
    }

    // MARK: - Fixtures

    private static func shortRow(id: String = "short") -> SessionRowModel {
        var row = SessionRowModel(
            id: id, signalState: .finished, name: "AISM",
            activityLabel: "fertig", durationText: "8m", confidenceText: "exakt",
            accessibilityLabel: "AISM fertig")
        row.detail = SessionDetail(lines: [
            (label: "Projekt", value: "AISM"),
            (label: "Status", value: "fertig"),
            (label: "Status seit", value: "8m"),
            (label: "KI", value: "Codex"),
        ])
        return row
    }

    private static func tallRow(id: String = "tall") -> SessionRowModel {
        var row = SessionRowModel(
            id: id, signalState: .needsInput, name: "Orchestrator",
            activityLabel: "wartet", durationText: "6m", confidenceText: "exakt",
            accessibilityLabel: "Orchestrator wartet")
        row.detail = SessionDetail(lines: [
            (label: "Projekt", value: "Orchestrator"),
            (label: "Chat", value: "Analysiere Cursor, Conductor, Superset-Workspaces und die Rollout-Abnahme"),
            (label: "Status", value: "wartet"),
            (label: "Status seit", value: "6m"),
            (label: "KI", value: "Claude Code"),
            (label: "Sitzung", value: "2h 11m"),
            (label: "Fenster", value: "VS Code"),
        ])
        row.usage = SessionUsagePresentation(
            kind: .subscription,
            contextText: "Konto · Kontingent",
            metrics: [
                SessionUsageMetric(
                    id: "five-hours", label: "5 Std.", value: "73 % übrig",
                    detail: "Zurücksetzung am 28.08. um 18:30 Uhr",
                    remainingFraction: 0.73),
                SessionUsageMetric(
                    id: "week", label: "7 Tage", value: "41,5 % übrig",
                    detail: "Zurücksetzung am 02.09. um 09:00 Uhr",
                    remainingFraction: 0.415),
            ])
        return row
    }

    private func nearTopRail() throws -> NSRect {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached to the test runner.")
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return NSRect(
            x: visible.minX + 60, y: visible.maxY - 104,
            width: Self.railWidth, height: 52)
    }

    private func expectedHeight(_ row: SessionRowModel) -> CGFloat {
        OnScreenWindowSampler.fittedCardHeight(
            title: row.name, detail: row.detail, usage: row.usage,
            signalState: row.signalState, width: Self.cardWidth)
    }

    private func settle(_ seconds: TimeInterval = 0.3) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Card frame relative to the sampled rail's origin, so a Space switch on
    /// the runner during the test cannot shift the comparison.
    private struct RelativeCard: Equatable {
        let offset: NSPoint
        let size: NSSize
    }

    /// Rail and card come from one WindowServer snapshot: two separate
    /// listings could straddle a Space transition on the runner and disagree
    /// about the horizontal offset.
    private func onlyCard(
        _ harness: Harness, _ moment: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> RelativeCard {
        let snapshot = OnScreenWindowSampler.ownWindows()
        let found = snapshot.filter {
            $0.windowNumber != harness.rail.windowNumber
                && abs($0.frame.width - Self.cardWidth) <= 2 && $0.frame.height > 20
        }
        XCTAssertEqual(
            found.count, 1, "expected exactly one card window at \(moment), got \(found.count)",
            file: file, line: line)
        guard let first = found.first else { throw XCTestError(.failureWhileWaiting) }
        XCTAssertEqual(
            first.windowNumber, harness.coordinator.infoWindow.windowNumber,
            "the only card-shaped window is not the coordinator's card at \(moment)",
            file: file, line: line)
        guard let rail = snapshot.first(where: { $0.windowNumber == harness.rail.windowNumber }) else {
            XCTFail("harness rail is not on screen at \(moment)", file: file, line: line)
            throw XCTestError(.failureWhileWaiting)
        }
        return RelativeCard(
            offset: NSPoint(x: first.frame.minX - rail.frame.minX, y: first.frame.minY - rail.frame.minY),
            size: first.frame.size)
    }

    /// Top edge 8 pt below the rail bottom; the card is centred on the hovered
    /// dot (slot A or B of the harness), kept 8 pt inside the visible frame.
    /// Which of the two dots owns the card depends on the test, so either
    /// expected position is accepted.
    private func assertBelowRail(
        _ card: RelativeCard, rail: NSRect, _ moment: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let top = card.offset.y + card.size.height
        XCTAssertEqual(
            top, -Self.clearance, accuracy: 2,
            "card top is \(top) pt relative to the rail bottom, expected -8 at \(moment)",
            file: file, line: line)
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let expected = [Harness.slotA, Harness.slotB].map { slot -> CGFloat in
            let proposed = rail.minX + slot.midX - Self.cardWidth / 2
            let clamped = min(
                max(proposed, visible.minX + SessionInfoPlacement.screenInset),
                visible.maxX - SessionInfoPlacement.screenInset - Self.cardWidth)
            return clamped - rail.minX
        }
        XCTAssertTrue(
            expected.contains { abs(card.offset.x - $0) <= 2 },
            "card x \(card.offset.x) is not centred on a dot (expected one of \(expected)) at \(moment)",
            file: file, line: line)
    }

    // MARK: - Mechanism 3: same-row tracking-view replacement

    func testSameRowViewReplacementKeepsCardVisibleAfterStaleTeardownExit() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let first = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(first, slot: Harness.slotA)
        try await settle(0.2)
        assertBelowRail(try onlyCard(harness, "after first enter"), rail: rail, "after first enter")

        // SwiftUI rebuilds the representable under the same row ID; the new
        // view sees the stationary pointer and enters, then the old view is
        // torn down and emits its exit late.
        _ = harness.addTrackingView(for: row, slot: Harness.slotA)
        try await settle(0.05)
        first.removeFromSuperview()
        try await settle(0.4)

        XCTAssertEqual(
            harness.coordinator.hoveredRowID, row.id,
            "late teardown exit from the replaced view cleared the newer owner")
        assertBelowRail(try onlyCard(harness, "after stale teardown"), rail: rail, "after stale teardown")
    }

    // MARK: - Mechanism 1: frozen rail anchor

    func testRowsRefreshRePlacesCardAgainstMovedRail() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        assertBelowRail(try onlyCard(harness, "before move"), rail: rail, "before move")

        let moved = rail.offsetBy(dx: 24, dy: -160)
        harness.rail.setFrame(moved, display: true)
        harness.coordinator.refresh(trigger: "rowsRefresh")
        try await settle(0.3)

        assertBelowRail(try onlyCard(harness, "after move + refresh"), rail: moved, "after move + refresh")
    }

    func testRailMoveNotificationRePlacesCardWithoutARowsTick() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)

        let moved = rail.offsetBy(dx: 0, dy: -120)
        harness.rail.setFrame(moved, display: true)
        harness.coordinator.railFrameDidChange(trigger: "railMoved")
        try await settle(0.3)

        assertBelowRail(try onlyCard(harness, "after railFrameDidChange"), rail: moved, "after railFrameDidChange")
    }

    // MARK: - Mechanism 2: hover during an animated rail frame change

    func testHoverDuringRailAnimationEndsAgainstTheFinalFrame() async throws {
        let final = try nearTopRail()
        // Board → compact folds with the top edge pinned; mid-fold the rail is
        // still much taller than 52 pt.
        let intermediate = NSRect(
            x: final.minX, y: final.maxY - 300, width: final.width, height: 300)
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: intermediate, rows: [row])
        defer { harness.tearDown() }

        harness.isRailAnimating = true
        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.1)

        harness.rail.setFrame(final, display: true)
        harness.isRailAnimating = false
        harness.coordinator.railFrameDidChange(trigger: "railAnimationEnded")
        try await settle(0.3)

        XCTAssertEqual(harness.coordinator.hoveredRowID, row.id)
        assertBelowRail(try onlyCard(harness, "after animation"), rail: final, "after animation")
    }

    /// Chip A → chip B while the rail animates for longer than the 0.12 s
    /// hide grace: the enter for B invalidates A's pending hide, so the open
    /// card does not vanish mid-animation, and B is presented against the
    /// final frame once the animation ends (Codex review finding #1,
    /// 2026-09-04).
    func testOwnershipTransferDuringRailAnimationKeepsCardAndPresentsNewOwner() async throws {
        let final = try nearTopRail()
        let a = Self.shortRow(id: "A")
        let b = Self.tallRow(id: "B")
        let harness = Harness.make(railFrame: final, rows: [a, b])
        defer { harness.tearDown() }

        let viewA = harness.addTrackingView(for: a, slot: Harness.slotA)
        let viewB = harness.addTrackingView(for: b, slot: Harness.slotB)
        try harness.enter(viewA, slot: Harness.slotA)
        try await settle(0.2)
        _ = try onlyCard(harness, "A before animation")

        // The fold starts: the rail is tall mid-animation.
        harness.isRailAnimating = true
        harness.rail.setFrame(
            NSRect(x: final.minX, y: final.maxY - 300, width: final.width, height: 300),
            display: true)
        try harness.exit(viewA)
        // No wait here: the enter must land inside the 0.12 s hide grace, and
        // a wall-clock gap below it races that timer on a slow runner.
        try harness.enter(viewB, slot: Harness.slotB)
        // Longer than the hide grace, like a real 0.34 s fold.
        try await settle(0.3)
        XCTAssertEqual(harness.coordinator.hoveredRowID, b.id)
        XCTAssertTrue(
            harness.coordinator.infoWindow.isShowing,
            "the open card vanished while the rail was animating")

        harness.rail.setFrame(final, display: true)
        harness.isRailAnimating = false
        harness.coordinator.railFrameDidChange(trigger: "railAnimationEnded")
        try await settle(0.3)

        let card = try onlyCard(harness, "after animation with owner change")
        assertBelowRail(card, rail: final, "after animation with owner change")
        XCTAssertEqual(card.size.height, expectedHeight(b), accuracy: 2)
    }

    /// Exit without a new owner during an animation still hides: only an
    /// ownership transfer keeps the card.
    func testExitWithoutNewOwnerDuringRailAnimationHides() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        harness.isRailAnimating = true
        try harness.exit(view)
        try await settle(0.3)

        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
    }

    /// `clear()` is what panel hide, show and mode changes call; it must drop
    /// ownership and the card, not only the mirrored chrome row ID (Codex
    /// review finding #5, 2026-09-04).
    func testClearDropsOwnershipAndCard() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        var mirrored: [String?] = []
        harness.coordinator.onHoveredRowIDChanged = { mirrored.append($0) }
        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        _ = try onlyCard(harness, "before clear")

        harness.coordinator.clear()
        try await settle(0.1)

        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
        XCTAssertEqual(mirrored, [row.id, nil])
        // A refresh after clear must not resurrect the card.
        harness.coordinator.refresh(trigger: "rowsRefresh")
        try await settle(0.1)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
    }

    // MARK: - Mechanism 5: measurement lagging a root-view swap

    func testQuickShortToTallChipSwitchUsesTheTallContentHeight() async throws {
        let rail = try nearTopRail()
        let short = Self.shortRow(id: "A")
        let tall = Self.tallRow(id: "B")
        let harness = Harness.make(railFrame: rail, rows: [short, tall])
        defer { harness.tearDown() }

        let viewA = harness.addTrackingView(for: short, slot: Harness.slotA)
        let viewB = harness.addTrackingView(for: tall, slot: Harness.slotB)
        try harness.enter(viewA, slot: Harness.slotA)
        try await settle(0.05)
        try harness.enter(viewB, slot: Harness.slotB)
        viewA.mouseExited(with: try Harness.event())
        try await settle(0.3)

        let card = try onlyCard(harness, "after A→B")
        XCTAssertEqual(harness.coordinator.hoveredRowID, tall.id)
        assertBelowRail(card, rail: rail, "after A→B")
        XCTAssertEqual(
            card.size.height, expectedHeight(tall), accuracy: 2,
            "card shows B's content at a stale height")
    }

    // MARK: - Mechanism 4: above-flipped card must not drift when content grows

    func testAboveFlippedCardKeepsBottomEdgeWhenContentGrows() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached to the test runner.")
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let rail = NSRect(
            x: visible.minX + 60, y: visible.minY + 30,
            width: Self.railWidth, height: 52)
        var row = Self.shortRow(id: "grow")
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        let before = try onlyCard(harness, "short above")
        XCTAssertEqual(
            before.offset.y, rail.height + Self.clearance, accuracy: 2,
            "short card not 8 pt above the rail")

        row.detail = Self.tallRow(id: "grow").detail
        row.usage = Self.tallRow(id: "grow").usage
        harness.rows = [row]
        harness.coordinator.refresh(trigger: "rowsRefresh")
        try await settle(0.4)

        let after = try onlyCard(harness, "tall above")
        XCTAssertEqual(
            after.offset.y, rail.height + Self.clearance, accuracy: 2,
            "bottom edge drifted away from the rail after growth")
        XCTAssertEqual(after.size.height, expectedHeight(row), accuracy: 2)
        XCTAssertLessThanOrEqual(
            rail.maxY + Self.clearance + after.size.height, visible.maxY + 2,
            "card left the visible frame")
    }

    func testCrossingIntoCardCancelsHideAndLeavingCardReleasesOwner() async throws {
        let row = Self.tallRow()
        let harness = Harness.make(railFrame: try nearTopRail(), rows: [row])
        defer { harness.tearDown() }
        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try harness.exit(view)
        // Deliver through the actual scroll view's AppKit tracking callback.
        harness.coordinator.infoWindow.contentScrollView.mouseEntered(with: try Harness.event())
        try await settle(0.2)
        XCTAssertEqual(harness.coordinator.hoveredRowID, row.id)
        XCTAssertTrue(harness.coordinator.infoWindow.isShowing)
        view.mouseExited(with: try Harness.event())
        harness.coordinator.refresh()
        XCTAssertTrue(harness.coordinator.infoWindow.isShowing)
        harness.coordinator.infoWindow.contentScrollView.mouseExited(with: try Harness.event())
        try await settle(0.2)
        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
        harness.coordinator.infoWindow.contentScrollView.mouseEntered(with: try Harness.event())
        XCTAssertNil(harness.coordinator.hoveredRowID, "a hidden card cannot resurrect its old owner")
    }

    func testOverlayRoundTripRefreshRetainsTheRowButCannotResurrectAClearedCard() async throws {
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: try nearTopRail(), rows: [row])
        defer { harness.tearDown() }
        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        harness.overlayBlocksCard = true
        harness.coordinator.refresh(trigger: "overlayChanged")
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
        harness.coordinator.handleCardHover(isInside: true)
        XCTAssertEqual(harness.coordinator.hoveredRowID, row.id)
        harness.overlayBlocksCard = false
        harness.coordinator.refresh(trigger: "overlayChanged")
        XCTAssertTrue(harness.coordinator.infoWindow.isShowing)
        harness.coordinator.clear()
        harness.coordinator.handleCardHover(isInside: true)
        harness.coordinator.refresh()
        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
    }

    func testOverlayHidingAnInteractiveCardDropsItsOwnership() async throws {
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: try nearTopRail(), rows: [row])
        defer { harness.tearDown() }
        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try harness.exit(view)
        harness.coordinator.handleCardHover(isInside: true)
        harness.overlayBlocksCard = true
        harness.coordinator.refresh(trigger: "overlayChanged")
        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
        harness.overlayBlocksCard = false
        harness.coordinator.refresh(trigger: "overlayChanged")
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing, "overlay dismissal cannot invent a pointer over a hidden card")
    }

    func testNewRowWinsOverStaleCardExitAndRemovedCardOwnerIsCleared() async throws {
        let a = Self.shortRow(id: "A")
        let b = Self.shortRow(id: "B")
        let harness = Harness.make(railFrame: try nearTopRail(), rows: [a, b])
        defer { harness.tearDown() }
        let viewA = harness.addTrackingView(for: a, slot: Harness.slotA)
        let viewB = harness.addTrackingView(for: b, slot: Harness.slotB)
        try harness.enter(viewA, slot: Harness.slotA)
        harness.coordinator.handleCardHover(isInside: true)
        try harness.enter(viewB, slot: Harness.slotB)
        harness.coordinator.handleCardHover(isInside: false)
        try await settle(0.2)
        XCTAssertEqual(harness.coordinator.hoveredRowID, b.id)
        XCTAssertTrue(harness.coordinator.infoWindow.isShowing)
        harness.coordinator.handleCardHover(isInside: true)
        harness.rows = [a]
        harness.coordinator.refresh()
        XCTAssertNil(harness.coordinator.hoveredRowID)
        XCTAssertFalse(harness.coordinator.infoWindow.isShowing)
    }

    // MARK: - Stationary pointer through refreshes

    func testStationaryPointerSurvivesTenRefreshes() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        let initial = try onlyCard(harness, "initial")

        for tick in 1...10 {
            var refreshed = row
            refreshed.detail = SessionDetail(lines: [
                (label: "Projekt", value: "AISM"),
                (label: "Status", value: "fertig"),
                (label: "Status seit", value: "\(8 + tick)m"),
                (label: "KI", value: "Codex"),
            ])
            harness.rows = [refreshed]
            harness.coordinator.refresh(trigger: "rowsRefresh")
            try await settle(0.1)
            let card = try onlyCard(harness, "tick \(tick)")
            XCTAssertEqual(card, initial, "card frame jumped on tick \(tick)")
            XCTAssertEqual(harness.coordinator.hoveredRowID, row.id)
        }
    }

    // MARK: - Delayed hide cancellation and adjacent chips

    func testReEnterBeforeDelayedHideKeepsTheCard() async throws {
        let rail = try nearTopRail()
        let row = Self.shortRow()
        let harness = Harness.make(railFrame: rail, rows: [row])
        defer { harness.tearDown() }

        let view = harness.addTrackingView(for: row, slot: Harness.slotA)
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.2)
        try harness.exit(view)
        // No wait here: the enter must land inside the 0.12 s hide grace, and
        // a wall-clock gap below it races that timer on a slow runner.
        try harness.enter(view, slot: Harness.slotA)
        try await settle(0.4)

        XCTAssertEqual(harness.coordinator.hoveredRowID, row.id)
        assertBelowRail(try onlyCard(harness, "after re-enter"), rail: rail, "after re-enter")
    }

    func testAdjacentChipsWithStaleNeighborExitKeepLastEnteredOwner() async throws {
        let rail = try nearTopRail()
        let a = Self.shortRow(id: "A")
        let b = Self.shortRow(id: "B")
        let harness = Harness.make(railFrame: rail, rows: [a, b])
        defer { harness.tearDown() }

        let viewA = harness.addTrackingView(for: a, slot: Harness.slotA)
        let viewB = harness.addTrackingView(for: b, slot: Harness.slotB)
        try harness.enter(viewA, slot: Harness.slotA)
        try await settle(0.2)
        // Overlapping hit slop: B enters before A's exit arrives.
        try harness.enter(viewB, slot: Harness.slotB)
        viewA.mouseExited(with: try Harness.event())
        try await settle(0.3)

        XCTAssertEqual(harness.coordinator.hoveredRowID, b.id)
        assertBelowRail(try onlyCard(harness, "after A→B sweep"), rail: rail, "after A→B sweep")
    }
}
