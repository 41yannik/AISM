import XCTest
import AppKit
import SwiftUI
import InstallerKit
import UIModel
@testable import AppKitUI

@MainActor
final class PanelControllerTests: XCTestCase {
    final class InvocationBox: @unchecked Sendable {
        var value: RelayInvocation
        init(_ value: RelayInvocation) { self.value = value }
    }

    func testAppConfigReevaluatesLiveRelayInvocation() {
        let box = InvocationBox(RelayInvocation(executable: "/old/aism-relay", arguments: []))
        let config = AppConfig(
            socketPath: "/tmp/aism.sock",
            stateURL: URL(fileURLWithPath: "/tmp/state.json"),
            settingsURL: URL(fileURLWithPath: "/tmp/settings.json"),
            relayInvocationSource: { box.value })

        XCTAssertEqual(config.relayInvocation.executable, "/old/aism-relay")
        box.value = RelayInvocation(executable: "/moved/aism-relay", arguments: [])
        XCTAssertEqual(config.relayInvocation.executable, "/moved/aism-relay")
    }

    func testTrackingViewBalancesEnterAndTeardownExitOnce() throws {
        let view = SessionChipHoverView.TrackingView(
            frame: NSRect(
                x: 0, y: 0,
                width: HorizontalPanelLayout.slotWidth,
                height: HorizontalPanelLayout.chipHeight))
        var events: [Bool] = []
        view.onHover = { _, inside in events.append(inside) }
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .mouseMoved,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0))

        view.mouseEntered(with: event)
        view.mouseEntered(with: event)
        view.viewWillMove(toWindow: nil)
        view.mouseExited(with: event)

        XCTAssertEqual(events, [true, false])
    }

    func testTrackingViewRearmReplacesAreaInsteadOfStacking() {
        let frame = NSRect(
            x: 0, y: 0,
            width: HorizontalPanelLayout.slotWidth,
            height: HorizontalPanelLayout.chipHeight)
        let view = SessionChipHoverView.TrackingView(frame: frame)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: true)
        // Default close() extra-releases the window and crashes the test process.
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layout()
        view.rearm()
        XCTAssertEqual(view.trackingAreas.count, 1)
        view.rearm()
        XCTAssertEqual(view.trackingAreas.count, 1)
        window.close()
    }

    func testShowHideAndBoardChangesClearCentralHoverOwnership() {
        let chrome = PanelChromeModel()

        chrome.setHoveredRowID("show-row")
        chrome.setVisible(true)
        XCTAssertNil(chrome.hoveredRowID)

        chrome.setHoveredRowID("hide-row")
        chrome.setVisible(false)
        XCTAssertNil(chrome.hoveredRowID)

        chrome.setHoveredRowID("board-row")
        chrome.setPresentationMode(.board)
        XCTAssertNil(chrome.hoveredRowID)
    }

    func testWindowResolutionSleepsWithoutSessionsUnlessDiagnosticsForcesInventory() {
        XCTAssertFalse(
            AppDelegate.shouldRunWindowResolution(
                sessionCount: 0, forceHostInventory: false))
        XCTAssertTrue(
            AppDelegate.shouldRunWindowResolution(
                sessionCount: 1, forceHostInventory: false))
        XCTAssertTrue(
            AppDelegate.shouldRunWindowResolution(
                sessionCount: 0, forceHostInventory: true))
    }

    func testEscapeKeyCodeIsRecognizedExclusively() {
        XCTAssertTrue(PanelController.isEscape(keyCode: 53))
        XCTAssertFalse(PanelController.isEscape(keyCode: 36))
        XCTAssertFalse(PanelController.isEscape(keyCode: 49))
    }

    func testEscapeDismissesOnlyLocalKeyEvents() {
        XCTAssertTrue(PanelChromePolicy.shouldHideOnEscape(eventIsLocal: true))
        XCTAssertFalse(PanelChromePolicy.shouldHideOnEscape(eventIsLocal: false))
        XCTAssertTrue(PanelController.isEscape(keyCode: 53))
    }

    func testOverlayModeFloatsAcrossSpaces() {
        XCTAssertEqual(PanelController.windowLevel(for: .overlay), .floating)
        let behavior = PanelController.collectionBehavior(for: .overlay)
        XCTAssertTrue(behavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(behavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(PanelController.dismissesOnOutsideClick)
    }

    func testAccessoryPanelDoesNotActivateOrDisappearWithAnotherApp() {
        let accessory = PanelController.makeAccessoryPanel()

        XCTAssertTrue(accessory.styleMask.contains(.borderless))
        XCTAssertTrue(accessory.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(accessory.hidesOnDeactivate)
        XCTAssertFalse(accessory.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(accessory.isMovable)
        XCTAssertFalse(accessory.isReleasedWhenClosed)
    }

    /// The exact board dimensions are pinned once, in `SessionBoardTests`.
    /// What matters here is the relation the controller depends on: whichever
    /// empty state the rail is showing, expanding must still grow the window.
    func testBoardIsLargerThanEveryCompactEmptyState() {
        for kind in EmptyStateKind.all {
            let compactEmpty = HorizontalPanelLayout.size(
                sessionCount: 0, maximumWidth: 2000, emptyState: kind)
            XCTAssertGreaterThan(SessionBoardLayout.size.width, compactEmpty.width, "\(kind)")
            XCTAssertGreaterThan(SessionBoardLayout.size.height, compactEmpty.height, "\(kind)")
        }
    }

    func testOnboardingWindowUsesPreferredSizeAndCentersOnMainDisplay() {
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)
        XCTAssertEqual(
            OnboardingWindowLayout.initialContentSize(in: visible),
            NSSize(width: 780, height: 640))
        let origin = OnboardingWindowLayout.centeredOrigin(
            windowSize: NSSize(width: 780, height: 640), in: visible)
        XCTAssertEqual(origin.x, 330)
        XCTAssertEqual(origin.y, 142.5)
    }

    func testOnboardingWindowCentersInsideSecondDisplayCoordinates() {
        let second = NSRect(x: 1440, y: -180, width: 1920, height: 1080)
        let origin = OnboardingWindowLayout.centeredOrigin(
            windowSize: NSSize(width: 780, height: 640), in: second)
        XCTAssertEqual(origin.x, 2010)
        XCTAssertEqual(origin.y, 40)
        XCTAssertEqual(
            OnboardingWindowLayout.maximumContentSize(in: second),
            NSSize(width: 1728, height: 972))
    }

    func testOnboardingWindowCapsContentAtNinetyPercent() {
        let compact = NSRect(x: 0, y: 0, width: 800, height: 600)
        XCTAssertEqual(
            OnboardingWindowLayout.initialContentSize(in: compact),
            NSSize(width: 720, height: 540))
    }
}

// MARK: Panel content sizing

@MainActor
final class PanelContentSizingTests: XCTestCase {

    /// Deriving Auto Layout constraints from the SwiftUI content made every
    /// layout pass re-measure the whole view graph, which the breathing
    /// signals then triggered at display rate. Measured: 48 % of a core while
    /// the panel was open, 2.2 % after. This pins the switch that did it.
    func testPanelContentDoesNotDeriveItsSizeFromTheContent() {
        let hosting = NSHostingView(rootView: EmptyView())

        PanelController.configureAsPanelContent(hosting)

        XCTAssertTrue(
            hosting.sizingOptions.isEmpty,
            "this is the switch that stopped the layout loop")
        XCTAssertTrue(hosting.autoresizingMask.contains(.width))
        XCTAssertTrue(hosting.autoresizingMask.contains(.height))
    }

    /// The half of the change that could regress: with sizing derivation off,
    /// the content must still fill the window rather than collapse.
    func testPanelContentStillFillsItsWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: true)
        let hosting = NSHostingView(rootView: EmptyView())
        PanelController.configureAsPanelContent(hosting)
        window.contentView = hosting

        window.setContentSize(NSSize(width: 640, height: 200))
        window.layoutIfNeeded()

        XCTAssertEqual(hosting.frame.size, NSSize(width: 640, height: 200))
    }
}
