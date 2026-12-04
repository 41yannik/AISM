import XCTest
import SwiftUI
import UIModel
@testable import AppKitUI

/// The board's status text must carry the same colour as the dot and legend
/// line of its state, not the colour of the bucket it shares with others.
final class SessionBoardStatusColorTests: XCTestCase {
    func testEveryStatusTextUsesItsOwnStateColour() {
        let states: [SessionSignalState] = [
            .working, .backgroundActive, .needsInput, .finished, .error,
            .uncertain, .inactive, .idle,
        ]
        for state in states {
            XCTAssertEqual(
                SessionBoardView.statusColor(for: state),
                SignalPalette.color(SignalPalette.role(for: state)).swiftUI, "\(state)")
        }
    }

    func testErrorTextIsNotTheWaitingYellow() {
        XCTAssertNotEqual(
            SessionBoardView.statusColor(for: .error),
            SessionBoardView.statusColor(for: .needsInput))
    }
}
