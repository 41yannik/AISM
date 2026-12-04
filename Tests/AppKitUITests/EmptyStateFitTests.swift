import XCTest
import AppKit
import SwiftUI
import UIModel
@testable import AppKitUI

/// The empty state comes in two shapes. A title-only state ("Keine Sessions")
/// sits in the dot row: the beacon in the first slot, the title beside it, in
/// the populated rail's own box. Every other state is a card: a dot beside a
/// title, a detail line that may wrap once, and an optional action button
/// below the text. Both boxes are narrow on purpose, so nothing guarantees the
/// German copy fits except these tests: they measure the real strings with the
/// real fonts against the real layout constants.
final class EmptyStateFitTests: XCTestCase {

    private let titleFont = NSFont.systemFont(
        ofSize: HorizontalPanelLayout.emptyStateTitleFontSize, weight: .semibold)
    private let detailFont = NSFont.systemFont(
        ofSize: HorizontalPanelLayout.emptyStateDetailFontSize, weight: .regular)
    private let buttonFont = NSFont.systemFont(
        ofSize: HorizontalPanelLayout.emptyStateActionFontSize, weight: .medium)
    private let idleFont = NSFont.systemFont(
        ofSize: HorizontalPanelLayout.idleStateFontSize, weight: .regular)

    /// A one-point font change must fail a test, not ellipsize a title.
    private let fontDriftHeadroom: CGFloat = 8

    /// ChromeButtonStyle adds 8 points of padding on each side.
    private let buttonPadding: CGFloat = 16
    /// The action button row: ChromeButtonStyle's minimum height plus the gap
    /// above it (VStack spacing 4 + the button's own top padding 2).
    private let buttonRowHeight: CGFloat = 22 + 6
    /// VStack spacing between the title line and the detail block.
    private let titleDetailGap: CGFloat = 4

    private var cardKinds: [EmptyStateKind] { EmptyStateKind.all.filter { !$0.isTitleOnly } }
    private var titleOnlyKinds: [EmptyStateKind] { EmptyStateKind.all.filter(\.isTitleOnly) }

    /// Everything beside the card's text column: the rail's outer padding, the
    /// card padding, the beacon and the gap between beacon and text.
    ///
    /// The beacon costs *twice* its diameter: `SignalButton` frames the dot at
    /// `diameter * 2` so the halo has room to fall off inside its own layer.
    /// This model counted it once, which understated the chrome by 10 points and
    /// left the longest title with 0.6 pt of room while the test reported a
    /// comfortable 10. That is why the title was one font revision away from
    /// silently ellipsizing.
    ///
    /// Exactly one `emptyStateContentSpacing` gap is charged, between the beacon
    /// and the text column. The card used to end in a `Spacer`, which as a third
    /// HStack element bought a second gap; the text column is left-aligned by
    /// its frame now, so that gap is gone.
    private var cardChrome: CGFloat {
        2 * HorizontalPanelLayout.horizontalPadding
            + 2 * HorizontalPanelLayout.emptyStateCardPadding
            + 2 * HorizontalPanelLayout.emptyStateBeaconDiameter
            + HorizontalPanelLayout.emptyStateContentSpacing
    }

    /// Everything beside the in-rail title: the rail's outer padding, one
    /// signal slot for the beacon and the slot gap after it.
    private var idleChrome: CGFloat {
        2 * HorizontalPanelLayout.horizontalPadding
            + HorizontalPanelLayout.slotWidth
            + HorizontalPanelLayout.slotSpacing
    }

    /// Each state is measured against the box it actually gets.
    private func availableTextWidth(for kind: EmptyStateKind) -> CGFloat {
        HorizontalPanelLayout.emptyStateSize(for: kind).width
            - (kind.isTitleOnly ? idleChrome : cardChrome)
    }

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func lineHeight(_ font: NSFont) -> CGFloat {
        ("Ag" as NSString).size(withAttributes: [.font: font]).height
    }

    /// Greedy word wrap with the same measurements TextKit uses; asserts along
    /// the way that no single word overflows the column.
    private func wrappedLineCount(_ text: String, font: NSFont, available: CGFloat) -> Int {
        let spaceWidth = width(" ", font)
        var lines = 1
        var current: CGFloat = 0
        for word in text.split(separator: " ") {
            let wordWidth = width(String(word), font)
            XCTAssertLessThanOrEqual(
                wordWidth, available,
                "'\(word)' alone overflows the column")
            if current == 0 {
                current = wordWidth
            } else if current + spaceWidth + wordWidth <= available {
                current += spaceWidth + wordWidth
            } else {
                lines += 1
                current = wordWidth
            }
        }
        return lines
    }

    // MARK: Title-only states in the rail

    func testTheIdleTitleReadsKeineSessions() {
        XCTAssertEqual(EmptyStateKind.noSessions.title, "Keine Sessions")
        XCTAssertEqual(titleOnlyKinds, [.noSessions])
    }

    /// The in-rail title is `lineLimit(1)` in the narrowest box the panel has,
    /// so it gets an explicit margin instead of a bare "it fits today".
    func testTitleOnlyStatesFitBesideTheBeaconWithHeadroom() {
        for kind in titleOnlyKinds {
            let available = availableTextWidth(for: kind)
            let needed = width(kind.title, idleFont)
            XCTAssertLessThanOrEqual(
                needed, available - fontDriftHeadroom,
                "\(kind) title needs \(Int(needed)) pt, has \(Int(available)) pt")
        }
    }

    /// The idle box is the smallest that holds the header and the message: the
    /// header floor. Wider would be a box the message does not need.
    func testTheIdleBoxIsTheHeaderFloor() {
        for kind in titleOnlyKinds {
            let box = HorizontalPanelLayout.emptyStateSize(for: kind)
            XCTAssertEqual(box.width, HorizontalPanelLayout.headerMinimumWidth, "\(kind)")
            XCTAssertEqual(box.height, HorizontalPanelLayout.height, "\(kind)")
        }
    }

    /// One line of the in-rail type fits the chip row it replaces.
    func testTitleOnlyStatesFitTheChipRow() {
        XCTAssertLessThanOrEqual(lineHeight(idleFont), HorizontalPanelLayout.chipHeight)
    }

    // MARK: Problem cards

    func testEveryCardTitleFitsOnOneLine() {
        for kind in cardKinds {
            let available = availableTextWidth(for: kind)
            let needed = width(kind.title, titleFont)
            XCTAssertLessThanOrEqual(
                needed, available,
                "\(kind) title needs \(Int(needed)) pt, has \(Int(available)) pt")
        }
    }

    func testEveryCardDetailFitsInTwoLines() {
        for kind in cardKinds where kind.showsDetail {
            XCTAssertLessThanOrEqual(
                wrappedLineCount(
                    kind.detail, font: detailFont, available: availableTextWidth(for: kind)),
                2,
                "\(kind) detail must wrap to at most two lines")
        }
    }

    func testEveryActionButtonFitsOnItsOwnRow() {
        for kind in EmptyStateKind.all {
            guard let action = kind.actionTitle else { continue }
            XCTAssertFalse(kind.isTitleOnly, "\(kind) has an action but no card for it")
            let available = availableTextWidth(for: kind)
            let needed = width(action, buttonFont) + buttonPadding
            XCTAssertLessThanOrEqual(
                needed, available,
                "\(kind) action '\(action)' needs \(Int(needed)) pt")
        }
    }

    /// A state that offers a fix must also explain what is wrong: dropping the
    /// detail line from one of those would leave a bare title over a button.
    func testEveryStateThatOffersAnActionAlsoExplainsItself() {
        for kind in EmptyStateKind.all where kind.actionTitle != nil {
            XCTAssertTrue(kind.showsDetail, "\(kind) offers a fix without saying why")
            XCTAssertFalse(kind.detail.isEmpty, "\(kind)")
        }
    }

    /// The card area is the state's own height minus header and bottom padding;
    /// every card (title, maybe detail lines, maybe a button) must fit inside
    /// the box that state actually gets.
    func testEveryCardFitsItsOwnVerticalBudget() {
        for kind in cardKinds {
            let budget =
                HorizontalPanelLayout.emptyStateSize(for: kind).height
                - HorizontalPanelLayout.headerHeight
                - HorizontalPanelLayout.bottomPadding
            var needed = lineHeight(titleFont)
            if kind.showsDetail {
                let detailLines = CGFloat(
                    wrappedLineCount(
                        kind.detail, font: detailFont, available: availableTextWidth(for: kind)))
                needed += titleDetailGap + detailLines * lineHeight(detailFont)
            }
            if kind.actionTitle != nil { needed += buttonRowHeight }
            XCTAssertLessThanOrEqual(
                needed, budget,
                "\(kind) needs \(Int(needed)) pt of \(Int(budget)) pt")
        }
    }

    /// The copy that once overflowed the card stays rejected: an overlong title
    /// still has no second line.
    func testTheCardStillRejectsTheCopyThatOnceOverflowedIt() {
        XCTAssertGreaterThan(
            width("Integration zeigt auf einen alten Pfad", titleFont),
            HorizontalPanelLayout.emptyStateCardWidth - cardChrome)
    }

    /// Since `allResting` was removed with the finished-hide clock, no shipped
    /// detail wraps: every one fits on a single line. The two-line budget is
    /// therefore unused headroom right now. Recorded rather than removed,
    /// because shrinking the card is a design decision, not a test fix, and
    /// this assertion is what will notice when copy grows back into it.
    func testNoShippedDetailCurrentlyNeedsItsSecondLine() {
        for kind in cardKinds where kind.showsDetail {
            XCTAssertLessThanOrEqual(
                width(kind.detail, detailFont), availableTextWidth(for: kind),
                "\(kind) now wraps; the two-line budget is in use again")
        }
    }

    // MARK: Real layout, not a hand-modeled chrome budget

    /// Every measurement above models the chrome by hand — padding, beacon
    /// diameter, spacing — added up as its own separate formula next to the
    /// real view. That model is exactly what drifted out of sync once
    /// already: it charged the beacon one diameter where `SignalButton` draws
    /// it at two (the halo needs room), and reported 10 pt of slack on the
    /// longest title where the real card had 0.6.
    ///
    /// These render the actual `PanelEmptyStateView` and check the result
    /// against the actual box — the same real geometry the app draws, with no
    /// separate model of the chrome to fall out of sync with it.
    private func host<V: View>(_ view: V, width: CGFloat?) -> NSHostingView<AnyView> {
        let root = width.map { AnyView(view.frame(width: $0)) } ?? AnyView(view.fixedSize())
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width ?? 600, height: 600)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    func testEveryRealEmptyStateFitsItsRealBox() {
        for kind in EmptyStateKind.all {
            let box = HorizontalPanelLayout.emptyStateSize(for: kind)
            let budget =
                box.height - HorizontalPanelLayout.headerHeight
                - HorizontalPanelLayout.bottomPadding
            let size = host(
                PanelEmptyStateView(kind: kind, actions: .inert), width: box.width
            ).fittingSize
            XCTAssertLessThanOrEqual(
                size.height, budget,
                "\(kind) needs \(Int(size.height)) pt, box gives \(Int(budget))")
        }
    }

    /// The in-rail row at its natural width, beacon and title untruncated,
    /// must fit between the rail's paddings with the same headroom the
    /// measured model above demands.
    func testTheRealIdleRowFitsTheRailWithHeadroom() {
        for kind in titleOnlyKinds {
            let box = HorizontalPanelLayout.emptyStateSize(for: kind)
            let natural = host(
                PanelEmptyStateView(kind: kind, actions: .inert), width: nil
            ).fittingSize
            XCTAssertLessThanOrEqual(
                natural.width + 2 * HorizontalPanelLayout.horizontalPadding,
                box.width - fontDriftHeadroom,
                "\(kind) row needs \(Int(natural.width)) pt in a \(Int(box.width)) pt rail")
            XCTAssertLessThanOrEqual(natural.height, HorizontalPanelLayout.chipHeight, "\(kind)")
        }
    }
}
