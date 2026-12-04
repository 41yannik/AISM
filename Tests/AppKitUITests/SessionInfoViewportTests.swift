import AppKit
import XCTest
import UIModel
@testable import AppKitUI

@MainActor
final class SessionInfoViewportTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 70, width: 1280, height: 762)
    private let rail = NSRect(x: 222, y: 380, width: 199, height: 52)
    private var detail: SessionDetail {
        SessionDetail(
            lines: [
                (label: "Projekt", value: "Viewport fixture"),
                (label: "Status", value: "wartet"),
            ]
                + (1...30).map { (label: "Feld \($0)", value: "Synthetischer Wert \($0)") })
    }

    func testOverflowIsScrollableToItsEndAndRefreshPreservesThePosition() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached")
        let window = SessionInfoWindow(visibleFrame: { self.visible })
        defer { window.close() }
        let wasActive = NSApp.isActive
        func present(_ id: String, _ content: SessionDetail) {
            window.present(
                title: "Viewport fixture", detail: content, usage: nil,
                signalState: .needsInput, railFrame: rail, sessionID: id)
        }
        present("A", detail)
        try await Task.sleep(for: .milliseconds(100))
        let frame = try XCTUnwrap(window.reportedFrame)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.height, 302, accuracy: 1)
        XCTAssertGreaterThan(window.naturalContentSize.height, frame.height)
        let scroll = window.contentScrollView
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(document.isFlipped)
        XCTAssertFalse(try XCTUnwrap(scroll.window).ignoresMouseEvents)
        XCTAssertTrue(try XCTUnwrap(scroll.window).styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
        let wheel = try XCTUnwrap(
            CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel,
                wheelCount: 1, wheel1: -100, wheel2: 0, wheel3: 0))
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0, "wheel events must reach the overflow document")
        // Drive the actual AppKit document scrolling path used by the scroller.
        document.scroll(NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
        let bottom = scroll.documentVisibleRect
        XCTAssertGreaterThan(bottom.minY, 0)
        XCTAssertEqual(bottom.maxY, document.frame.height, accuracy: 1)
        var refreshed = detail
        refreshed.lines.append((label: "Status seit", value: "9m"))
        for _ in 0..<10 { present("A", refreshed) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(scroll.documentVisibleRect.minY, bottom.minY, accuracy: 1)
        XCTAssertEqual(window.reportedFrame, frame)
        XCTAssertEqual(NSApp.isActive, wasActive, "scrolling must not activate the app")
        present("B", detail)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1, "new session starts at its headline")
        document.scroll(NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
        present("B", SessionDetail(lines: [(label: "Projekt", value: "Short")]))
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1, "shrinking content clamps the offset")
    }

    func testViewportResizeClampsTheExistingScrollOffsetAfterLayout() throws {
        var screen = visible
        let window = SessionInfoWindow(visibleFrame: { screen })
        defer { window.close() }
        func present() {
            window.present(
                title: "Viewport fixture", detail: detail, usage: nil,
                signalState: .needsInput, railFrame: rail, sessionID: "A")
        }
        present()
        let scroll = window.contentScrollView
        let document = try XCTUnwrap(scroll.documentView)
        document.scroll(NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
        let initialOffset = scroll.documentVisibleRect.minY
        // Larger below-rail viewport: bottom reading position must clamp to
        // the new maximum, rather than retain an origin past the document end.
        screen.origin.y -= 150
        screen.size.height += 150
        present()
        XCTAssertLessThan(scroll.documentVisibleRect.minY, initialOffset)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, document.frame.height, accuracy: 1)
        XCTAssertTrue(screen.contains(try XCTUnwrap(window.reportedFrame)))
        let enlargedOffset = scroll.documentVisibleRect.minY
        screen = visible
        present()
        XCTAssertEqual(scroll.documentVisibleRect.minY, enlargedOffset, accuracy: 1)
    }

    func testDocumentCanBeRenderedAtBothEndsOfTheViewport() throws {
        guard let output = ProcessInfo.processInfo.environment["AISM_RENDER_DIR"] else {
            throw XCTSkip("Set AISM_RENDER_DIR for synthetic viewport captures")
        }
        let window = SessionInfoWindow(visibleFrame: { self.visible })
        defer { window.close() }
        window.present(
            title: "Viewport fixture", detail: detail, usage: nil,
            signalState: .needsInput, railFrame: rail, sessionID: "A")
        let scroll = window.contentScrollView
        let document = try XCTUnwrap(scroll.documentView)
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for end in ["top", "bottom"] {
            if end == "bottom" {
                document.scroll(NSPoint(x: 0, y: document.frame.height - scroll.contentSize.height))
            }
            scroll.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
            scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("hover-viewport-\(end).png"))
        }
    }
}
