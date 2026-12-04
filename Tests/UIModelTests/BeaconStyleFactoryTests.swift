import XCTest
import DomainCore
@testable import UIModel

/// Every state is drawn as the same plain glowing dot, so shape distinguishes
/// nothing. These tests hold the line on the channels that took over: hue,
/// pulse rhythm and brightness, plus a ring signature that appears only when
/// the user asks to differentiate without colour.
final class BeaconStyleFactoryTests: XCTestCase {

    private let allStates = [
        SessionSignalState.working, .needsInput, .finished,
        .idle, .error, .uncertain, .inactive, .backgroundActive,
    ]

    func testEveryStateAndConfidenceCombinationProducesAGlowingDot() {
        for state in allStates {
            for confidence in [Confidence.exact, .heuristic, .unknown] {
                let style = BeaconStyleFactory.style(for: state, confidence: confidence)
                XCTAssertGreaterThan(style.glowRadius, 0, "\(state)/\(confidence)")
                XCTAssertGreaterThan(style.core.opacity, 0, "\(state)/\(confidence)")
            }
        }
    }

    /// A status light is a lit dot. The ring is a substitute channel and must
    /// stay out of the way when colour is available.
    func testNoRingUnlessColourIsUnavailable() {
        for state in allStates {
            XCTAssertEqual(BeaconStyleFactory.style(for: state).ringWidth, 0, "\(state)")
            XCTAssertTrue(BeaconStyleFactory.style(for: state).ringDash.isEmpty, "\(state)")
            XCTAssertGreaterThan(
                BeaconStyleFactory.style(for: state, differentiateWithoutColor: true).ringWidth,
                0, "\(state)")
        }
    }

    /// The traffic-light semantics are stable everywhere: green is ready,
    /// yellow needs a response, orange reports a failure and red means the
    /// agent is busy.
    func testStatusRolesUseTheCorrectTrafficLightMeaningOnDarkPanel() {
        let working = SignalPalette.color(.working)
        let needs = SignalPalette.color(.needsInput)
        let finished = SignalPalette.color(.finished)
        let error = SignalPalette.color(.error)
        let idle = SignalPalette.color(.idle)
        let uncertain = SignalPalette.color(.uncertain)

        XCTAssertEqual(working, SignalColor(hex: 0xFF5261))
        XCTAssertEqual(needs, SignalColor(hex: 0xFFE600))
        XCTAssertEqual(finished, SignalColor(hex: 0x00FF7A))
        XCTAssertEqual(
            error, SignalColor(hex: 0xFF9500),
            "errors get their own orange; red stays exclusive to busy")
        XCTAssertEqual(idle, finished, "an idle session is ready for a new task")
        XCTAssertEqual(uncertain, SignalColor(hex: 0x8A8F94))
        XCTAssertNotEqual(working, needs)
        XCTAssertNotEqual(working, finished)

        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.working), .busy)
        XCTAssertEqual(SignalPalette.bucket(for: SessionSignalState.needsInput), .attention)
        XCTAssertEqual(SignalPalette.bucket(for: SessionSignalState.finished), .ready)
        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.error), .attention)
        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.idle), .ready)
        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.uncertain), .neutral)
    }

    /// A finish that has gone cold is neither a fresh result nor unvouched
    /// evidence, so it gets its own hue and its own bucket instead of
    /// borrowing green or grey.
    func testInactiveHasItsOwnHueBucketAndStillness() {
        let inactive = SignalPalette.color(.inactive)
        XCTAssertEqual(inactive, SignalColor(hex: 0xA78BFA))
        XCTAssertEqual(SignalPalette.color(.inactive, on: .light), SignalColor(hex: 0x6D28D9))
        XCTAssertNotEqual(inactive, SignalPalette.color(.finished))
        XCTAssertNotEqual(inactive, SignalPalette.color(.uncertain))

        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.inactive), .inactive)
        XCTAssertEqual(SignalPalette.bucket(for: SessionSignalState.inactive), .inactive)
        XCTAssertEqual(SignalPalette.role(for: SessionSignalState.inactive), .inactive)

        let style = BeaconStyleFactory.style(for: .inactive)
        XCTAssertEqual(style.core, inactive)
        XCTAssertNil(style.pulse, "an inactive session has nothing to announce")
        XCTAssertFalse(SessionSignalState.inactive.animates)
        XCTAssertEqual(
            BeaconStyleFactory.style(for: .inactive, differentiateWithoutColor: true).ringDash,
            [0.50, 1.07], "two sparse arcs are the non-colour channel")
        // The correctness floor still outranks the age statement.
        XCTAssertEqual(
            BeaconStyleFactory.style(for: .inactive, confidence: .unknown).core,
            SignalPalette.color(.uncertain))
    }

    /// Background work is running work, but not the user-blocking kind: its
    /// own blue, its own bucket, and a pulse slower than working's.
    func testBackgroundActiveHasItsOwnHueBucketAndRhythm() {
        let background = SignalPalette.color(.backgroundActive)
        XCTAssertEqual(background, SignalColor(hex: 0x0A84FF))
        XCTAssertEqual(
            SignalPalette.color(.backgroundActive, on: .light),
            SignalColor(hex: 0x0064D8))
        XCTAssertNotEqual(background, SignalPalette.color(.working))
        XCTAssertNotEqual(background, SignalPalette.color(.finished))
        XCTAssertNotEqual(background, SignalPalette.color(.inactive))

        XCTAssertEqual(SignalPalette.bucket(for: SignalRole.backgroundActive), .background)
        XCTAssertEqual(
            SignalPalette.role(for: SessionSignalState.backgroundActive),
            .backgroundActive)

        let style = BeaconStyleFactory.style(for: .backgroundActive)
        XCTAssertEqual(style.core, background)
        let pulse = style.pulse
        XCTAssertNotNil(pulse, "running work announces itself")
        let workingPeriod = BeaconStyleFactory.style(for: .working).pulse?.period ?? 0
        XCTAssertGreaterThan(
            pulse?.period ?? 0, workingPeriod,
            "calmer than a main turn: nothing blocks the user")
        XCTAssertEqual(
            pulse?.maxGlowOpacity, 1,
            "signal blue must reach its full halo at panel size")
        XCTAssertTrue(SessionSignalState.backgroundActive.animates)
        XCTAssertEqual(
            BeaconStyleFactory.style(
                for: .backgroundActive,
                differentiateWithoutColor: true
            ).ringDash,
            [0.157, 0.192], "nine dashes are the non-colour channel")
        // The correctness floor still outranks the background statement.
        XCTAssertEqual(
            BeaconStyleFactory.style(for: .backgroundActive, confidence: .unknown).core,
            SignalPalette.color(.uncertain))
    }

    /// Error keeps its place in the attention bucket but wears its own orange
    /// instead of the needsInput yellow, and its rhythm remains distinct from
    /// an ordinary input request.
    func testNeedsInputAndErrorKeepDistinctColourAndRhythm() {
        let needsInput = BeaconStyleFactory.style(for: .needsInput)
        let error = BeaconStyleFactory.style(for: .error)
        XCTAssertNotEqual(needsInput.core, error.core)
        XCTAssertNotEqual(needsInput.pulse?.period, error.pulse?.period)
    }

    /// Two tiers, not a ladder. A coloured dot means vouched live status and
    /// always burns at full strength: the earlier "slightly dimmer for
    /// heuristic evidence" was not readable at the 9-point dot the panel
    /// draws, it only made the rail look uneven. The safety net is the state
    /// override, not a dimmer glow.
    func testHeuristicEvidenceRendersIdenticallyToExact() {
        for state in allStates {
            XCTAssertEqual(
                BeaconStyleFactory.style(for: state, confidence: .heuristic),
                BeaconStyleFactory.style(for: state, confidence: .exact),
                "\(state)")
        }
    }

    /// The grey dot is the only reduced tier, and it reduces by hue and
    /// stillness rather than by a weaker glow: a dim glow disappears at panel
    /// size, a grey unmoving dot does not.
    func testUncertainIsTheOnlyReducedTier() {
        let uncertain = BeaconStyleFactory.style(for: .uncertain)
        let working = BeaconStyleFactory.style(for: .working)
        XCTAssertEqual(uncertain.core, SignalColor(hex: 0x8A8F94))
        XCTAssertNil(uncertain.pulse, "the grey dot never breathes")
        XCTAssertEqual(uncertain.glowRadius, working.glowRadius)
        XCTAssertEqual(uncertain.haloOpacity, working.haloOpacity)
    }

    /// The breath is glow brightness only: nothing in the style asks the dot
    /// to change size, and needsInput swings widest because it is the one
    /// state waiting for the user.
    func testTheBreathIsGlowOnlyAndNeedsInputSwingsWidest() throws {
        let working = try XCTUnwrap(BeaconStyleFactory.style(for: .working).pulse)
        let needsInput = try XCTUnwrap(BeaconStyleFactory.style(for: .needsInput).pulse)
        let error = try XCTUnwrap(BeaconStyleFactory.style(for: .error).pulse)
        for pulse in [working, needsInput, error] {
            XCTAssertEqual(pulse.maxGlowOpacity, 1)
            XCTAssertGreaterThan(pulse.minGlowOpacity, 0)
            XCTAssertLessThan(pulse.minGlowOpacity, pulse.maxGlowOpacity)
        }
        XCTAssertLessThan(needsInput.minGlowOpacity, working.minGlowOpacity)
        XCTAssertLessThan(needsInput.minGlowOpacity, error.minGlowOpacity)
        XCTAssertLessThan(error.period, working.period, "an error is the fastest rhythm")
    }

    func testSessionRowModelThreadsIsResting() {
        let row = SessionRowModel(
            id: "x", signalState: .finished, name: "p",
            activityLabel: "fertig", durationText: "12m",
            confidenceText: "exakt", accessibilityLabel: "p",
            isResting: true)
        XCTAssertTrue(row.isResting)
        let board = SessionBoardProjection.boardRows(from: [row])
        XCTAssertEqual(board.first?.isResting, true)
    }

    func testUnknownConfidenceIsShownAsUncertainWhateverTheActivityWas() {
        let uncertain = BeaconStyleFactory.style(for: .uncertain)
        for state in allStates {
            let style = BeaconStyleFactory.style(for: state, confidence: .unknown)
            XCTAssertEqual(style.core, uncertain.core, "\(state)")
            XCTAssertNil(style.pulse, "an unvouched state must not animate")
        }
    }

    func testReduceMotionRemovesEveryPulseWithoutRemovingTheDistinction() {
        var buckets = Set<SignalBucket>()
        for state in allStates {
            let style = BeaconStyleFactory.style(for: state, reduceMotion: true)
            XCTAssertNil(style.pulse, "\(state)")
            XCTAssertGreaterThan(style.glowRadius, 0, "the glow stays, only the motion goes")
            buckets.insert(SignalPalette.bucket(for: state))
        }
        XCTAssertEqual(
            buckets, [.ready, .attention, .busy, .neutral, .inactive, .background],
            "without motion, every status family must stay distinct")
    }

    /// With colour unavailable AND the shape fixed to a circle, weight and
    /// rhythm are all that is left, so every pair must differ in one of them.
    ///
    /// "Differ" means differ at the size the panel actually draws: a chip's dot
    /// is 9 points, where a ring-width difference of 0.02 is a fifth of a pixel
    /// and two states that pass an inequality check still look identical. The
    /// countable channels at that size are the number of dashes and how much of
    /// the ring they cover.
    ///
    /// The pulse deliberately does not count here. It is absent under Reduce
    /// Motion and while the panel is hidden, and `working` and `idle` were
    /// relying on it: both drew a plain solid ring, differing only in a
    /// sub-pixel width.
    func testDifferentiateWithoutColorGivesEveryStatePairANonColourDifference() {
        let styles = allStates.map {
            ($0, BeaconStyleFactory.style(for: $0, differentiateWithoutColor: true))
        }
        /// Dashes around the circumference; a solid ring is treated as one.
        func segments(_ style: BeaconStyle) -> Double {
            guard style.ringDash.count == 2 else { return 1 }
            return Double.pi / (style.ringDash[0] + style.ringDash[1])
        }
        func dutyCycle(_ style: BeaconStyle) -> Double {
            guard style.ringDash.count == 2 else { return 1 }
            return style.ringDash[0] / (style.ringDash[0] + style.ringDash[1])
        }
        for (indexA, (stateA, styleA)) in styles.enumerated() {
            for (stateB, styleB) in styles.dropFirst(indexA + 1) {
                let countable = abs(segments(styleA) - segments(styleB)) >= 1.5
                let coverage = abs(dutyCycle(styleA) - dutyCycle(styleB)) >= 0.2
                XCTAssertTrue(
                    countable || coverage,
                    """
                    \(stateA) and \(stateB) are indistinguishable at chip size: \
                    \(String(format: "%.1f", segments(styleA))) vs \
                    \(String(format: "%.1f", segments(styleB))) dashes, \
                    duty \(String(format: "%.2f", dutyCycle(styleA))) vs \
                    \(String(format: "%.2f", dutyCycle(styleB)))
                    """)
            }
        }
    }

    func testIncreasedContrastRaisesOpacityAndStrengthensTheGlow() {
        for state in allStates {
            let standard = BeaconStyleFactory.style(for: state, contrast: .standard)
            let increased = BeaconStyleFactory.style(for: state, contrast: .increased)
            XCTAssertEqual(increased.core.opacity, 1, "\(state)")
            XCTAssertGreaterThan(increased.glowRadius, standard.glowRadius, "\(state)")
        }
    }

    func testIncreasedContrastAlsoThickensTheSubstituteRing() {
        for state in allStates {
            let standard = BeaconStyleFactory.style(
                for: state, contrast: .standard,
                differentiateWithoutColor: true)
            let increased = BeaconStyleFactory.style(
                for: state, contrast: .increased,
                differentiateWithoutColor: true)
            XCTAssertGreaterThan(increased.ringWidth, standard.ringWidth, "\(state)")
        }
    }

    func testHexInitialiserMatchesComponents() {
        let color = SignalColor(hex: 0x00FF7A)
        XCTAssertEqual(color.red, 0x00 / 255, accuracy: 0.001)
        XCTAssertEqual(color.green, 0xFF / 255, accuracy: 0.001)
        XCTAssertEqual(color.blue, 0x7A / 255, accuracy: 0.001)
    }

    func testEveryRoleHasAColour() {
        for role in SignalRole.allCases {
            XCTAssertGreaterThan(SignalPalette.color(role).opacity, 0, role.rawValue)
        }
    }
}

/// The old distinctness test compared numbers and passed while the states
/// visually converged: with a round line cap, every dash grows by half the
/// line width at each end, so thickening the ring closed the gaps and four of
/// six beacons rendered as the same plain thick ring. Only looking at the
/// rendered image caught it.
final class RingPatternLegibilityTests: XCTestCase {

    private let allStates = [
        SessionSignalState.working, .needsInput, .finished,
        .idle, .error, .uncertain, .inactive, .backgroundActive,
    ]

    /// A dash pattern only survives if the gap stays wider than the stroke.
    func testEveryGapIsWiderThanTheRingIsThick() {
        for state in allStates {
            for withoutColour in [false, true] {
                let style = BeaconStyleFactory.style(
                    for: state, differentiateWithoutColor: withoutColour)
                guard style.ringDash.count == 2 else { continue }
                XCTAssertGreaterThan(
                    style.ringDash[1], style.ringWidth,
                    "\(state) (withoutColour: \(withoutColour)): a gap narrower than the "
                        + "stroke closes up and the pattern disappears")
            }
        }
    }

    /// The mode exists to make states MORE distinguishable. Its gaps must
    /// therefore grow at least as fast as its ring width.
    func testDifferentiateWithoutColorWidensGapsAtLeastAsMuchAsTheRing() {
        for state in allStates {
            let plain = BeaconStyleFactory.style(for: state)
            let accessible = BeaconStyleFactory.style(
                for: state,
                differentiateWithoutColor: true)
            guard plain.ringDash.count == 2, accessible.ringDash.count == 2 else { continue }
            let widthFactor = accessible.ringWidth / plain.ringWidth
            let gapFactor = accessible.ringDash[1] / plain.ringDash[1]
            XCTAssertGreaterThanOrEqual(gapFactor, widthFactor, "\(state)")
        }
    }

    /// Dash signatures must differ in their duty cycle, not merely in absolute
    /// numbers: two patterns with the same dash-to-gap ratio look alike.
    func testDashedStatesHaveDistinctDutyCycles() {
        let cycles = allStates.compactMap { state -> Double? in
            let style = BeaconStyleFactory.style(for: state, differentiateWithoutColor: true)
            guard style.ringDash.count == 2 else { return nil }
            return (style.ringDash[0] / (style.ringDash[0] + style.ringDash[1]) * 100).rounded()
        }
        XCTAssertEqual(
            Set(cycles).count, cycles.count,
            "two dashed states share a duty cycle: \(cycles)")
    }
}
