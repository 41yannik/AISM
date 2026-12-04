import XCTest
import DomainCore
@testable import UIModel

/// The symbol presentation must say exactly what the dot says: same colour,
/// same `unknown` override, and no motion where the dot would be still.
final class SignalSymbolFactoryTests: XCTestCase {

    private let allStates = [
        SessionSignalState.working, .needsInput, .finished,
        .idle, .error, .uncertain, .inactive, .backgroundActive,
    ]

    func testEveryStateHasItsOwnSymbol() {
        let names = allStates.map { SignalSymbolFactory.systemName(for: $0) }
        XCTAssertEqual(Set(names).count, allStates.count)
    }

    func testSymbolColourMatchesTheDot() {
        for state in allStates {
            for contrast in [ContrastMode.standard, .increased] {
                XCTAssertEqual(
                    SignalSymbolFactory.spec(for: state, contrast: contrast).color,
                    BeaconStyleFactory.style(for: state, contrast: contrast).core,
                    "\(state)/\(contrast)")
            }
        }
    }

    /// STATE-001: unvouched evidence is shown as uncertain, never as the last
    /// known activity, and the uncertain symbol never moves.
    func testUnknownConfidenceShowsTheStillUncertainSymbol() {
        for state in allStates {
            let spec = SignalSymbolFactory.spec(for: state, confidence: .unknown)
            XCTAssertEqual(spec.systemName, SignalSymbolFactory.systemName(for: .uncertain))
            XCTAssertEqual(spec.color, SignalPalette.color(.uncertain))
            XCTAssertEqual(spec.motion, .none, "\(state)")
        }
    }

    func testReduceMotionStopsEverySymbol() {
        for state in allStates {
            XCTAssertEqual(
                SignalSymbolFactory.spec(for: state, reduceMotion: true).motion,
                .none, "\(state)")
        }
    }

    /// Only live activity moves; resting and unvouched states stay still.
    func testOnlyLiveStatesAnimate() {
        XCTAssertEqual(SignalSymbolFactory.spec(for: .working).motion, .spin(period: 1.6))
        XCTAssertEqual(
            SignalSymbolFactory.spec(for: .backgroundActive).motion,
            .spin(period: 3.2))
        XCTAssertEqual(SignalSymbolFactory.spec(for: .needsInput).motion, .bounce(pause: 0.9))
        XCTAssertEqual(SignalSymbolFactory.spec(for: .error).motion, .wiggle(pause: 0.6))
        XCTAssertEqual(SignalSymbolFactory.spec(for: .finished).motion, .settle)
        for state in [SessionSignalState.idle, .inactive, .uncertain] {
            XCTAssertEqual(SignalSymbolFactory.spec(for: state).motion, .none, "\(state)")
        }
    }

    /// A symbol animates exactly where the dot breathes, plus the one-time
    /// settle of a fresh result.
    func testSymbolMotionFollowsTheDotPulse() {
        for state in allStates where state != .finished {
            XCTAssertEqual(
                SignalSymbolFactory.spec(for: state).motion != .none,
                BeaconStyleFactory.style(for: state).pulse != nil, "\(state)")
        }
    }
}
