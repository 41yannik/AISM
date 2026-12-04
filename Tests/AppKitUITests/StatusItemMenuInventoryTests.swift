import XCTest
import AppKit
import AppCore
import UIModel
@testable import AppKitUI

/// The menu-bar item is the app's only always-visible surface. Its menu,
/// click dispatch and rendering are pinned here against a private status bar,
/// so no test ever adds an item to the real menu bar.
@MainActor
final class StatusItemMenuInventoryTests: XCTestCase {
    private final class Spy {
        var calls: [String] = []
        var presented: [(NSMenu, NSStatusBarButton)] = []
    }

    private var statusBar: NSStatusBar!
    private var controller: StatusItemController!
    private var spy: Spy!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        statusBar = NSStatusBar()
        spy = Spy()
        let spy = spy!
        controller = StatusItemController(
            model: makeFixtureAppModel(),
            onToggle: { spy.calls.append("toggle") },
            onQuit: { spy.calls.append("quit") },
            onDiagnostics: { spy.calls.append("diagnostics") },
            onMarkAllSeen: { spy.calls.append("markAllSeen") },
            onSettings: { spy.calls.append("settings") },
            onCheckForUpdates: { spy.calls.append("checkForUpdates") },
            statusBar: statusBar)
        controller.presentMenu = { menu, button in spy.presented.append((menu, button)) }
    }

    override func tearDown() {
        if let controller { statusBar.removeStatusItem(controller.statusItem) }
        controller = nil
        statusBar = nil
        spy = nil
        super.tearDown()
    }

    // MARK: Menu inventory

    func testMenuListsExactlyTheFiveCommandsInOrder() {
        let items = controller.menu.items
        XCTAssertEqual(items.count, 7)
        XCTAssertEqual(items.map(\.isSeparatorItem), [false, true, false, false, false, true, false])
        XCTAssertEqual(
            items.filter { !$0.isSeparatorItem }.map(\.title),
            [
                "Alle als gesehen markieren",
                "Einstellungen…",
                "Diagnosebericht (Support)…",
                "Nach Updates suchen …",
                "AISessionMonitor beenden",
            ])
    }

    func testKeyEquivalentsModifiersAndAlternateFlag() {
        let items = controller.menu.items
        let markSeen = items[0]
        let settings = items[2]
        let diagnostics = items[3]
        let updates = items[4]
        let quit = items[6]

        XCTAssertEqual(markSeen.keyEquivalent, "")
        XCTAssertFalse(markSeen.isAlternate)

        XCTAssertEqual(settings.keyEquivalent, ",")
        XCTAssertEqual(settings.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(settings.isAlternate)

        // The support report replaces "Einstellungen…" only while Option is
        // held: same key, Option added, flagged alternate, directly after it.
        XCTAssertEqual(diagnostics.keyEquivalent, ",")
        XCTAssertEqual(diagnostics.keyEquivalentModifierMask, [.command, .option])
        XCTAssertTrue(diagnostics.isAlternate)

        XCTAssertEqual(updates.keyEquivalent, "")
        XCTAssertFalse(updates.isAlternate)

        XCTAssertEqual(quit.keyEquivalent, "q")
        XCTAssertEqual(quit.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(quit.isAlternate)
    }

    func testEachMenuItemReachesItsOwnCallback() throws {
        let expected: [(index: Int, call: String)] = [
            (0, "markAllSeen"), (2, "settings"), (3, "diagnostics"), (4, "checkForUpdates"),
            (6, "quit"),
        ]
        for (index, call) in expected {
            spy.calls.removeAll()
            let item = controller.menu.items[index]
            let target = try XCTUnwrap(item.target as? StatusItemController, item.title)
            XCTAssertTrue(target === controller, item.title)
            let action = try XCTUnwrap(item.action, item.title)
            XCTAssertTrue(target.responds(to: action), item.title)
            _ = target.perform(action, with: item)
            XCTAssertEqual(spy.calls, [call], item.title)
        }
    }

    // MARK: Click dispatch

    func testButtonIsWiredToTheController() throws {
        let button = try XCTUnwrap(controller.statusItem.button)
        XCTAssertTrue(button.target === controller)
        XCTAssertEqual(button.action.map(NSStringFromSelector), "buttonClicked")
    }

    func testPrimaryClickTogglesThePanelWithoutTheMenu() throws {
        controller.handleClick(try mouseEvent(.leftMouseUp))
        controller.handleClick(nil)
        XCTAssertEqual(spy.calls, ["toggle", "toggle"])
        XCTAssertTrue(spy.presented.isEmpty)
    }

    func testSecondaryAndControlClickOpenTheMenuWithoutToggling() throws {
        controller.handleClick(try mouseEvent(.rightMouseUp))
        controller.handleClick(try mouseEvent(.leftMouseUp, modifiers: [.control]))
        XCTAssertEqual(spy.calls, [])
        XCTAssertEqual(spy.presented.count, 2)
        let button = try XCTUnwrap(controller.statusItem.button)
        for (menu, presentedFrom) in spy.presented {
            XCTAssertTrue(menu === controller.menu)
            XCTAssertTrue(presentedFrom === button)
        }
    }

    // MARK: Render

    func testRenderWhileTrackingIsAlive() throws {
        controller.render(
            StatusItemModel(
                badges: [], accessibleLabel: "2 arbeiten", trackingIsDead: false))
        let button = try XCTUnwrap(controller.statusItem.button)
        XCTAssertEqual(button.title, "")
        XCTAssertNotNil(button.image)
        XCTAssertEqual(button.imagePosition, .imageOnly)
        XCTAssertNil(button.contentTintColor)
        XCTAssertEqual(button.toolTip, "AI Session Monitor: 2 arbeiten")
        XCTAssertEqual(button.accessibilityLabel(), "AI Session Monitor, 2 arbeiten")
    }

    func testRenderWhileTrackingIsDeadWarnsInOrange() throws {
        controller.render(
            StatusItemModel(
                badges: [], accessibleLabel: "Keine Sitzungen, Tracking gestört",
                trackingIsDead: true))
        let button = try XCTUnwrap(controller.statusItem.button)
        XCTAssertNotNil(button.image)
        XCTAssertEqual(button.contentTintColor, .systemOrange)
        XCTAssertEqual(button.toolTip, "AI Session Monitor: Tracking gestört, im Panel prüfen")
        XCTAssertEqual(
            button.accessibilityLabel(),
            "AI Session Monitor, Keine Sitzungen, Tracking gestört")

        // And back: the warning must not stick once tracking recovers.
        controller.render(StatusItemModel(badges: [], accessibleLabel: "Keine Sitzungen"))
        XCTAssertNil(button.contentTintColor)
        XCTAssertEqual(button.toolTip, "AI Session Monitor: Keine Sitzungen")
    }

    func testInitialRenderUsesTheModelsStatusItem() throws {
        let button = try XCTUnwrap(controller.statusItem.button)
        XCTAssertNotNil(button.image)
        XCTAssertNil(button.contentTintColor)
        XCTAssertEqual(button.toolTip?.hasPrefix("AI Session Monitor: "), true)
    }

    // MARK: Glyph embedding

    /// A square item is only as wide as the bar is thick (20 to 24 pt), which
    /// once clipped the monitor's sides; the item must hold the full glyph.
    func testStatusItemIsAsWideAsTheGlyph() throws {
        XCTAssertEqual(controller.statusItem.length, NSStatusItem.variableLength)
        XCTAssertNotEqual(controller.statusItem.length, NSStatusItem.squareLength)
        let button = try XCTUnwrap(controller.statusItem.button)
        button.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(
            button.bounds.width, SessionMonitorIconRenderer.glyphSize.width,
            "the item must hold the glyph at its full width")
    }

    /// Proportional only and never up: a shorter bar shrinks the monitor as a
    /// whole instead of cropping (`.scaleNone`) or stretching it
    /// (`.scaleAxesIndependently`).
    func testButtonNeverScalesTheGlyphsAxesIndependently() throws {
        let button = try XCTUnwrap(controller.statusItem.button)
        XCTAssertEqual(button.imageScaling, .scaleProportionallyDown)
        XCTAssertNotEqual(button.imageScaling, .scaleAxesIndependently)
    }

    /// What the button actually draws keeps the glyph's aspect: the ink's
    /// bounding box matches `glyphSize`, neither cropped nor stretched.
    func testRenderedButtonKeepsTheGlyphAspect() throws {
        let size = SessionMonitorIconRenderer.glyphSize
        let expected = size.width / size.height
        let drawn = try XCTUnwrap(inkBounds(renderedButton()), "the button draws no glyph")
        XCTAssertEqual(
            drawn.width / drawn.height, expected, accuracy: expected * 0.05,
            "drawn \(drawn.size), glyph \(size)")
        XCTAssertEqual(
            drawn.height, size.height * Self.renderScale, accuracy: 1,
            "the button must draw the glyph at full height")
    }

    /// Regression guard, green before and after the item fix: the narrower
    /// blind warning symbol still renders in the same variable-length item
    /// and draws no wider than the symbol image itself.
    func testBlindSymbolRendersInsideTheSameItem() throws {
        controller.render(
            StatusItemModel(
                badges: [], accessibleLabel: "Tracking gestört", trackingIsDead: true))
        let rep = try renderedButton()
        let drawn = try XCTUnwrap(inkBounds(rep), "the button draws no symbol")
        let symbol = try XCTUnwrap(controller.statusItem.button?.image)
        XCTAssertLessThanOrEqual(
            drawn.width, (symbol.size.width * Self.renderScale).rounded(.up),
            "drawn \(drawn.size), symbol \(symbol.size) pt")
        XCTAssertLessThanOrEqual(drawn.height, CGFloat(rep.pixelsHigh))
    }

    /// Fixed pixel density for every render, so a headless 1x runner and a
    /// Retina desk measure the same bitmap.
    private static let renderScale: CGFloat = 3

    /// Draws the button into a bitmap created at `renderScale`, not into one
    /// sized by the screen's backing scale.
    private func renderedButton() throws -> NSBitmapImageRep {
        let button = try XCTUnwrap(controller.statusItem.button)
        button.layoutSubtreeIfNeeded()
        let size = button.bounds.size
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((size.width * Self.renderScale).rounded()),
                pixelsHigh: Int((size.height * Self.renderScale).rounded()),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        button.cacheDisplay(in: button.bounds, to: rep)
        // A half-point button width (a 1x main display) rounds to whole pixels.
        XCTAssertEqual(
            CGFloat(rep.pixelsWide), (size.width * Self.renderScale).rounded(),
            "the render must not follow the screen's backing scale")
        return rep
    }

    /// Pixel bounding box of everything drawn with more than a quarter alpha.
    private func inkBounds(_ rep: NSBitmapImageRep) -> CGRect? {
        var minX = Int.max
        var maxX = -1
        var minY = Int.max
        var maxY = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0))
    }
}
