import XCTest
import AppKit
import UIModel
@testable import AppKitUI

/// The card is 230 pt wide whatever the rail looks like, centred on the dot
/// under the pointer and kept inside the visible frame.
@MainActor
final class HoverCardAnchorTests: XCTestCase {

    private func detail() -> SessionDetail {
        SessionDetail(lines: [
            (label: "Projekt", value: "AISM"), (label: "Status", value: "fertig"),
            (label: "Status seit", value: "1m"),
        ])
    }

    func testCardCentresOnTheAnchorAndKeepsItsFixedWidth() throws {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let window = SessionInfoWindow(visibleFrame: { visible })
        defer { window.close() }
        // A one-dot rail (154 pt): the old card was 223 pt and hung from it.
        let rail = NSRect(x: 700, y: 700, width: 154, height: 52)
        window.present(
            title: "AISM", detail: detail(), usage: nil, signalState: .finished,
            railFrame: rail, anchorX: 777)
        let frame = try XCTUnwrap(window.reportedFrame)
        XCTAssertEqual(frame.width, HorizontalPanelLayout.hoverCardWidth)
        XCTAssertEqual(frame.midX, 777, accuracy: 0.5)
    }

    func testCardWithoutAnchorKeepsTheRailsLeftEdge() throws {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let window = SessionInfoWindow(visibleFrame: { visible })
        defer { window.close() }
        let rail = NSRect(x: 700, y: 700, width: 154, height: 52)
        window.present(
            title: "AISM", detail: detail(), usage: nil, signalState: .finished,
            railFrame: rail)
        XCTAssertEqual(try XCTUnwrap(window.reportedFrame).minX, 700, accuracy: 0.5)
    }

    func testCardNearTheScreenEdgeStaysInsideTheInset() throws {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let window = SessionInfoWindow(visibleFrame: { visible })
        defer { window.close() }
        let rail = NSRect(x: 1500, y: 700, width: 154, height: 52)
        window.present(
            title: "AISM", detail: detail(), usage: nil, signalState: .finished,
            railFrame: rail, anchorX: 1590)
        let frame = try XCTUnwrap(window.reportedFrame)
        XCTAssertEqual(frame.maxX, visible.maxX - SessionInfoPlacement.screenInset, accuracy: 0.5)
    }

    func testRegistryReportsTheTrackingViewsScreenFrame() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached to the test runner.")
        let panel = NSWindow(
            contentRect: NSRect(x: 300, y: 300, width: 200, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false)
        let view = SessionChipHoverView.TrackingView(frame: NSRect(x: 10, y: 15, width: 22, height: 22))
        panel.contentView?.addSubview(view)
        let frame = try XCTUnwrap(HoverAnchorRegistry.shared.screenFrame(of: view.sourceID))
        XCTAssertEqual(frame.midX, 300 + 21, accuracy: 0.5)
        XCTAssertEqual(frame.width, 22, accuracy: 0.5)
        view.removeFromSuperview()
        XCTAssertNil(HoverAnchorRegistry.shared.screenFrame(of: view.sourceID), "no window, no frame")
    }
}
