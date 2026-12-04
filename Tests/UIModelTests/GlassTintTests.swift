import XCTest
import DomainCore
@testable import UIModel

/// The glass may let the desktop through, but never so much that a signal
/// stops being readable. Worst case: a pure white window behind the panel,
/// with no credit for the blur of the system material.
final class GlassTintTests: XCTestCase {

    private let states: [SessionSignalState] = [
        .working, .needsInput, .finished, .error, .idle, .uncertain, .inactive,
        .backgroundActive,
    ]

    func testEverySignalStaysVisibleAtTheFloor() {
        let backdrop = GlassTint.worstCaseBackdrop(tint: GlassTint.floor)
        for state in states {
            let colour = SignalPalette.color(SignalPalette.role(for: state))
            let ratio = colour.contrastRatio(over: backdrop)
            XCTAssertGreaterThanOrEqual(
                ratio, 3.0,
                "\(state) reaches only \(String(format: "%.2f", ratio)):1 at the tint floor")
        }
    }

    /// Documents why the floor is not lower: the same check fails at 0.75.
    func testTheFloorIsNotArbitrary() {
        let backdrop = GlassTint.worstCaseBackdrop(tint: 0.75)
        let weakest =
            states
            .map { SignalPalette.color(SignalPalette.role(for: $0)).contrastRatio(over: backdrop) }
            .min() ?? 0
        XCTAssertLessThan(weakest, 3.0)
    }

    func testTextStaysReadableAtTheStandardTint() {
        let backdrop = GlassTint.worstCaseBackdrop(tint: GlassTint.standard)
        XCTAssertGreaterThanOrEqual(
            SignalPalette.color(.textSecondary).contrastRatio(over: backdrop), 4.5)
        XCTAssertGreaterThanOrEqual(
            SignalPalette.color(.textPrimary).contrastRatio(over: backdrop), 7.0)
    }

    func testRequestedTintNeverFallsBelowTheFloor() {
        XCTAssertEqual(GlassTint.resolved(requested: nil), GlassTint.standard)
        XCTAssertEqual(GlassTint.resolved(requested: 0.4), GlassTint.floor)
        XCTAssertEqual(GlassTint.resolved(requested: 0.9), 0.9)
        XCTAssertEqual(GlassTint.resolved(requested: 3), 1.0)
        XCTAssertEqual(GlassTint.resolved(requested: .nan), GlassTint.standard)
    }

    func testStandardSitsAtOrAboveTheFloor() {
        XCTAssertGreaterThanOrEqual(GlassTint.standard, GlassTint.floor)
    }

    /// The windows' glass uses the Stilbook black. The panel keeps its own
    /// deeper `surfaceVoid` (operator decision 2026-10-03: the glass rail
    /// read grey next to the old one), so the two are not tied together.
    func testGlassUsesTheStilbookColours() {
        XCTAssertEqual(GlassTint.base, SignalColor(hex: 0x08090B))
        XCTAssertEqual(BrandAccent.yellow, SignalColor(hex: 0xFFD84D))
    }

    /// The window green is system green, kept apart from the status green so
    /// a settings control never reads as a finished session.
    func testAffirmativeAccentIsSystemGreenNotTheStatusGreen() {
        XCTAssertEqual(BrandAccent.affirmative, SignalColor(hex: 0x30D158))
        XCTAssertNotEqual(BrandAccent.affirmative, SignalPalette.color(SignalPalette.role(for: .finished)))
        XCTAssertEqual(SignalPalette.color(SignalPalette.role(for: .finished)), SignalColor(hex: 0x00FF7A))
        XCTAssertNotEqual(BrandAccent.affirmative, BrandAccent.yellow)
    }

    /// The primary action draws `GlassTint.base` on the green. White would
    /// fall short of WCAG AA, which is why the label is dark.
    func testPrimaryActionLabelIsReadableOnTheGreen() {
        let dark = GlassTint.base.contrastRatio(over: BrandAccent.affirmative)
        XCTAssertGreaterThanOrEqual(
            dark, 4.5, "dark label reaches only \(String(format: "%.2f", dark)):1")
        let white = SignalColor(hex: 0xFFFFFF).contrastRatio(over: BrandAccent.affirmative)
        XCTAssertLessThan(white, 4.5)
    }
}
