import XCTest
import AppKit
import UIModel
@testable import AppKitUI

final class GlassSurfaceTests: XCTestCase {

    func testLaunchOverrideIsClampedToTheFloor() {
        XCTAssertEqual(GlassSurfaceConfig.tint(environment: [:]), GlassTint.standard)
        XCTAssertEqual(
            GlassSurfaceConfig.tint(environment: ["AISM_GLASS_TINT": "0.5"]),
            GlassTint.floor)
        XCTAssertEqual(GlassSurfaceConfig.tint(environment: ["AISM_GLASS_TINT": "0.92"]), 0.92)
        XCTAssertEqual(
            GlassSurfaceConfig.tint(environment: ["AISM_GLASS_TINT": "glass"]),
            GlassTint.standard)
    }

    /// The mask is a nine-part image: corners keep their radius at any size.
    @MainActor
    func testMaskStretchesAroundFixedCorners() {
        let mask = GlassBackdrop.mask(cornerRadius: 14)
        XCTAssertEqual(mask.size, NSSize(width: 29, height: 29))
        XCTAssertEqual(mask.capInsets.top, 14)
        XCTAssertEqual(mask.capInsets.left, 14)
        XCTAssertEqual(mask.capInsets.bottom, 14)
        XCTAssertEqual(mask.capInsets.right, 14)
        XCTAssertEqual(mask.resizingMode, .stretch)
    }

    /// The material must not grey out when AISM is in the background, which a
    /// non-activating panel always is.
    @MainActor
    func testBackdropStaysActiveAndDark() {
        let view = GlassBackdrop.makeEffectView(cornerRadius: 14)
        XCTAssertEqual(view.state, .active)
        XCTAssertEqual(view.blendingMode, .behindWindow)
        XCTAssertEqual(view.material, .hudWindow)
        XCTAssertEqual(view.appearance?.name, .darkAqua)
        XCTAssertNotNil(view.maskImage)
        XCTAssertNil(GlassBackdrop.makeEffectView(cornerRadius: nil).maskImage)
    }

    @MainActor
    func testGlassWindowIsDarkAndLetsTheBackdropThrough() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        GlassWindow.configure(window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertFalse(window.isOpaque)
        XCTAssertEqual(window.backgroundColor, .clear)
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.hasShadow)
    }

    /// The window green (operator decision 2026-10-06) is for the titled
    /// windows only; the panel keeps the brand yellow.
    func testPanelKeepsYellowAndWindowsUseGreen() {
        XCTAssertEqual(PanelPalette.accent, BrandAccent.yellow.swiftUI)
        XCTAssertEqual(WindowPalette.affirmative, BrandAccent.affirmative.swiftUI)
        XCTAssertNotEqual(PanelPalette.accent, WindowPalette.affirmative)
    }

    /// The colours production draws with: the window tint and the primary
    /// action's fill are green, its label the dark glass base (white on the
    /// green misses 4.5:1, GlassTintTests).
    func testWindowTintAndPrimaryActionUseTheGreen() {
        XCTAssertEqual(WindowPalette.windowTint, BrandAccent.affirmative.swiftUI)
        XCTAssertEqual(GlassProminentButtonStyle.fill, BrandAccent.affirmative.swiftUI)
        XCTAssertEqual(GlassProminentButtonStyle.label, GlassTint.base.swiftUI)
    }
}
