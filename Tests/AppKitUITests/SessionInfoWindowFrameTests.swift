import AppKit
import CoreGraphics
import SwiftUI
import XCTest
import UIModel
@testable import AppKitUI

/// Live-window regression pinning the real `SessionInfoWindow` to the rail.
///
/// Unlike `SessionInfoPlacementTests` (pure math), this test drives the real
/// panel compound — placement, `setFrameTopLeftPoint` and NSHostingController
/// auto-sizing — and samples the on-screen frame via `CGWindowList`. It fails
/// if the card's top edge ever leaves `railBottom - clearance`, whether from a
/// placement regression or an auto-sizing fight, across runloop settling and
/// `updateContent` height changes.
@MainActor
final class SessionInfoWindowFrameTests: XCTestCase {

    /// Same width as the session monitor rail (minimum rail width).
    /// The narrowest rail since the header reads "AISM"; the card keeps its
    /// own floor and is therefore wider than this rail.
    private let railWidth: CGFloat = HorizontalPanelLayout.absoluteMinimumWidth
    private let cardWidth: CGFloat = HorizontalPanelLayout.hoverCardWidth

    /// Reproduces the currently reported AISM card at the installed rail's
    /// compact width and near-top position. This distinguishes a sizing or
    /// placement defect in SessionInfoWindow itself from the surrounding
    /// tracking/refresh lifecycle in PanelController.
    func testReportedAISMCardIsAdjacentAndFullyVisibleNearScreenTop() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached to the test runner.")

        let screen = NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let railFrame = NSRect(
            x: visible.midX - railWidth / 2,
            y: visible.maxY - 104,
            width: railWidth,
            height: 52)
        let detail = SessionDetail(lines: [
            (label: "Projekt", value: "AISM"),
            (label: "Chat", value: "Prüfe Ist-Zustand und Huereffekt"),
            (label: "Status", value: "fertig"),
            (label: "Status seit", value: "1m"),
            (label: "KI", value: "Codex"),
            (label: "Sitzung", value: "11m"),
            (label: "Fenster", value: "VS Code"),
        ])
        let expectedHeight = try fittedCardHeight(
            detail: detail, usage: nil, signalState: .finished, width: cardWidth)

        let infoWindow = SessionInfoWindow()
        defer { infoWindow.close() }
        infoWindow.present(
            title: "AISM", detail: detail, usage: nil,
            signalState: .finished,
            railFrame: railFrame)

        let cgFrame = try await waitForCardFrame(
            cardWidth: cardWidth, expectedHeight: expectedHeight, timeout: 1.0)
        let top = appKitTopY(ofCGFrame: cgFrame)
        let bottom = top - cgFrame.height
        XCTAssertEqual(
            top, railFrame.minY - SessionInfoPlacement.clearance, accuracy: 2,
            "reported card detached from the compact rail")
        XCTAssertEqual(
            cgFrame.height, expectedHeight, accuracy: 2,
            "reported card window clipped its fitted SwiftUI content")
        XCTAssertGreaterThanOrEqual(
            bottom, visible.minY - 2,
            "reported card extends below the visible screen")
    }

    func testCardTopStaysRailAdjacentThroughShowAndContentUpdates() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached to the test runner.")

        // Tall-card geometry on the runner's real screen: the rail is derived
        // from the measured card height below so the card fits on neither
        // side and must hang rail-adjacent below the rail instead of being
        // banished to the screen bottom.
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        let fullDetail = SessionDetail(lines: [
            (label: "Projekt", value: "Orchestrator"),
            (label: "Chat", value: "Analysiere Cursor, Conductor, Superset-Workspaces und die Rollout-Abnahme"),
            (label: "Status", value: "wartet"),
            (label: "Status seit", value: "6m"),
            (label: "KI", value: "Claude Code"),
            (label: "Sitzung", value: "2h 11m"),
            (label: "Fenster", value: "VS Code"),
        ])
        let usage = SessionUsagePresentation(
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
        // Shorter content with a different fitted height exercises the
        // updateContent re-placement path against the same anchor.
        let shortDetail = SessionDetail(lines: [
            (label: "Projekt", value: "Orchestrator"),
            (label: "Chat", value: "Kurze Zusammenfassung"),
            (label: "Status", value: "wartet"),
            (label: "Status seit", value: "6m"),
        ])

        // card floor applies: see railWidth
        let cardHeight = try fittedCardHeight(
            detail: fullDetail, usage: usage, signalState: .needsInput, width: cardWidth)

        // Place the rail so the card fits on neither side, derived from the
        // measured height so the geometry holds on any runner display:
        // - not below: space under the rail bottom must stay < cardHeight + 8,
        // - not above: space above the rail top must stay < cardHeight + 8.
        // Requires a card taller than half the visible frame; otherwise the
        // case is unconstructible on this runner and is safely skipped.
        let minBelow = visible.height - 60 - cardHeight + 20
        let maxBelow = cardHeight
        try XCTSkipIf(
            minBelow > maxBelow,
            "card (\(cardHeight) pt) too short to block both sides of a \(visible.height) pt screen")
        let railFrame = NSRect(
            x: visible.minX + 40, y: visible.minY + max(120, minBelow),
            width: railWidth, height: 52)
        let expectedTop = railFrame.minY - SessionInfoPlacement.clearance

        let infoWindow = SessionInfoWindow()
        defer { infoWindow.close() }

        infoWindow.present(
            title: "Orchestrator", detail: fullDetail, usage: usage,
            signalState: .needsInput,
            railFrame: railFrame)

        // The window may need one runloop tick before it appears on screen.
        let first = try await waitForCardTop(cardWidth: cardWidth, timeout: 1.0)
        assertRailAdjacent(first, expectedTop: expectedTop, moment: "show()")

        try await Task.sleep(nanoseconds: 300_000_000)
        assertRailAdjacent(
            try cardTop(cardWidth: cardWidth), expectedTop: expectedTop,
            moment: "0.3 s after show()")

        try await Task.sleep(nanoseconds: 700_000_000)
        assertRailAdjacent(
            try cardTop(cardWidth: cardWidth), expectedTop: expectedTop,
            moment: "1.0 s after show()")

        infoWindow.present(
            title: "Orchestrator", detail: shortDetail, usage: nil,
            signalState: .needsInput,
            railFrame: railFrame)
        try await Task.sleep(nanoseconds: 300_000_000)
        assertRailAdjacent(
            try cardTop(cardWidth: cardWidth), expectedTop: expectedTop,
            moment: "after updateContent()")
    }

    /// B13 mechanism 4: the default `.standardBounds` hosting options let the
    /// panel resize itself one run-loop turn after every content change.
    func testCardWindowNeverDerivesItsSizeFromTheContent() {
        let infoWindow = SessionInfoWindow()
        XCTAssertTrue(
            infoWindow.hostingSizingOptions.isEmpty,
            "the card window must be sized by SessionInfoWindow alone")
    }

    // MARK: - Sampling helpers

    /// Measures the fitted card height exactly the way `SessionInfoWindow`
    /// does, so the rail geometry is derived from the height the real panel
    /// will actually get.
    private func fittedCardHeight(
        detail: SessionDetail, usage: SessionUsagePresentation?,
        signalState: SessionSignalState, width: CGFloat
    ) throws -> CGFloat {
        let controller = NSHostingController(
            rootView: SessionInfoView(
                detail: detail, title: "Orchestrator", usage: usage,
                signalState: signalState, width: width))
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.invalidateIntrinsicContentSize()
        controller.view.needsLayout = true
        controller.view.layoutSubtreeIfNeeded()
        let measured = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        ).height
        guard measured.isFinite, measured > 0 else {
            XCTFail("unusable fitted card height \(measured)")
            throw XCTestError(.failureWhileWaiting)
        }
        return ceil(measured)
    }

    private func assertRailAdjacent(
        _ topY: CGFloat, expectedTop: CGFloat, moment: String
    ) {
        XCTAssertEqual(
            topY, expectedTop, accuracy: 2.0,
            "card top edge \(topY) is not rail-adjacent (expected \(expectedTop) ± 2) at \(moment)")
    }

    private func cardTop(cardWidth: CGFloat) throws -> CGFloat {
        guard let cgFrame = onScreenCardFrame(cardWidth: cardWidth) else {
            XCTFail("no on-screen window with width \(cardWidth) found")
            throw XCTestError(.failureWhileWaiting)
        }
        return appKitTopY(ofCGFrame: cgFrame)
    }

    private func waitForCardTop(
        cardWidth: CGFloat, timeout: TimeInterval
    ) async throws -> CGFloat {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let cgFrame = onScreenCardFrame(cardWidth: cardWidth) {
                return appKitTopY(ofCGFrame: cgFrame)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("window did not appear on screen within \(timeout) s")
        throw XCTestError(.failureWhileWaiting)
    }

    private func waitForCardFrame(
        cardWidth: CGFloat, expectedHeight: CGFloat, timeout: TimeInterval
    ) async throws -> NSRect {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let frame = onScreenCardFrame(cardWidth: cardWidth),
                abs(frame.height - expectedHeight) <= 2
            {
                return frame
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("window did not appear on screen within \(timeout) s")
        throw XCTestError(.failureWhileWaiting)
    }

    /// Own-PID on-screen window bounds in CG (top-down) coordinates, selected
    /// by the card width; ties resolved by the largest area.
    private func onScreenCardFrame(cardWidth: CGFloat) -> NSRect? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        var best: NSRect?
        for entry in list {
            guard entry[kCGWindowOwnerPID as String] as? Int == pid,
                let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                let x = (bounds["X"] as? NSNumber)?.doubleValue,
                let y = (bounds["Y"] as? NSNumber)?.doubleValue,
                let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                let height = (bounds["Height"] as? NSNumber)?.doubleValue
            else { continue }
            // The synthetic rail has no window; only the card matches the width.
            guard abs(CGFloat(width) - cardWidth) <= 2, height > 20 else { continue }
            let frame = NSRect(x: x, y: y, width: width, height: height)
            if best == nil || frame.width * frame.height > best!.width * best!.height {
                best = frame
            }
        }
        return best
    }

    /// CG y grows downward from the primary screen's top edge; AppKit grows
    /// upward from its bottom edge. The card's top edge in AppKit coordinates
    /// is therefore `globalHeight - cgMinY`.
    private func appKitTopY(ofCGFrame cgFrame: NSRect) -> CGFloat {
        let globalHeight =
            NSScreen.screens.first { $0.frame.origin == .zero }?
            .frame.height ?? NSScreen.main!.frame.height
        return globalHeight - cgFrame.minY
    }
}
