import XCTest
import DomainCore
@testable import UIModel

/// A signal that cannot be seen against the surface it sits on carries no
/// information. The panel is always dark, but the menu bar follows the system,
/// and the first rendering onto a light background showed the idle dot almost
/// vanishing into it.
final class SignalContrastTests: XCTestCase {

    private let states: [SessionSignalState] = [
        .working, .needsInput, .finished, .error, .idle, .uncertain, .inactive,
        .backgroundActive,
    ]

    /// 3:1 is the WCAG floor for non-text elements that carry meaning.
    private let floor = 3.0

    func testEveryStateColourIsVisibleOnTheDarkSurface() {
        for state in states {
            let colour = SignalPalette.color(SignalPalette.role(for: state), on: .dark)
            let ratio = colour.contrastRatio(over: SignalBackground.dark.color)
            XCTAssertGreaterThanOrEqual(
                ratio, floor,
                "\(state) on dark reaches only \(String(format: "%.2f", ratio)):1")
        }
    }

    func testEveryStateColourIsVisibleOnTheLightSurface() {
        for state in states {
            let colour = SignalPalette.color(SignalPalette.role(for: state), on: .light)
            let ratio = colour.contrastRatio(over: SignalBackground.light.color)
            XCTAssertGreaterThanOrEqual(
                ratio, floor,
                "\(state) on light reaches only \(String(format: "%.2f", ratio)):1")
        }
    }

    /// The panel's own background is darker than the menu bar's.
    func testEveryStateColourIsVisibleOnThePanel() {
        let panel = SignalPalette.color(.surfaceVoid)
        for state in states {
            let colour = SignalPalette.color(SignalPalette.role(for: state))
            XCTAssertGreaterThanOrEqual(
                colour.contrastRatio(over: panel), 4.5,
                "\(state) is too faint on the panel")
        }
    }

    /// The distinct meanings must retain distinct hues.
    func testDistinctBucketsDifferInColourOnEitherSurface() {
        let representatives: [SessionSignalState] = [
            .working, .needsInput, .finished, .inactive, .backgroundActive,
        ]
        for background in [SignalBackground.dark, .light] {
            for (indexA, stateA) in representatives.enumerated() {
                for stateB in representatives[(indexA + 1)...] {
                    let a = SignalPalette.color(SignalPalette.role(for: stateA), on: background)
                    let b = SignalPalette.color(SignalPalette.role(for: stateB), on: background)
                    let distance = abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue)
                    XCTAssertGreaterThan(
                        distance, 0.25,
                        "\(stateA) and \(stateB) are nearly the same colour on \(background)")
                }
            }
        }
    }

    /// The attention bucket keeps needsInput and error in one bucket, but they
    /// are different meanings: yellow asks the user to act, orange reports a
    /// failure. Sharing one hue made every error read as "waiting for you".
    func testErrorIsVisiblyDistinctFromNeedsInput() {
        let error = SignalPalette.color(.error)
        let needsInput = SignalPalette.color(.needsInput)
        XCTAssertNotEqual(error, needsInput)
        // Both hues saturate the red channel, so the hue separation lives in
        // green/blue; a red-only comparison would be blind to it.
        XCTAssertGreaterThan(abs(error.green - needsInput.green), 0.15)
        let light = SignalPalette.color(.error, on: .light)
        XCTAssertGreaterThanOrEqual(light.contrastRatio(over: SignalBackground.light.color), 3.0)
        XCTAssertGreaterThanOrEqual(
            error.contrastRatio(over: SignalBackground.dark.color), 3.0)
    }

    /// Ready partners share one semantic base. needsInput and error used to
    /// share theirs too, but error now has its own orange while staying in the
    /// attention bucket (see testErrorIsVisiblyDistinctFromNeedsInput).
    func testReadyAndAttentionPartnersShareTheirSemanticBase() {
        for background in [SignalBackground.dark, .light] {
            let needs = SignalPalette.color(.needsInput, on: background)
            let finished = SignalPalette.color(.finished, on: background)
            let idle = SignalPalette.color(.idle, on: background)
            XCTAssertNotEqual(needs, finished, "needsInput and finished on \(background)")
            XCTAssertEqual(finished, idle, "finished and idle on \(background)")
        }
    }

    /// Evidence nobody can vouch for reads as grey, and that grey must be
    /// unmistakable next to any live state. It is the only reduced tier, so if
    /// it ever converged with a coloured dot there would be nothing left to
    /// separate "I know this" from "I cannot see this".
    func testUncertainGrayIsVisiblyDistinctFromEveryColouredState() {
        let uncertain = SignalPalette.color(.uncertain)
        for state in [SessionSignalState.working, .needsInput, .finished, .inactive] {
            let colour = SignalPalette.color(SignalPalette.role(for: state))
            let distance =
                abs(uncertain.red - colour.red)
                + abs(uncertain.green - colour.green)
                + abs(uncertain.blue - colour.blue)
            XCTAssertGreaterThan(
                distance, 0.25,
                "\(state) is nearly the same colour as the grey dot")
        }
    }
}
