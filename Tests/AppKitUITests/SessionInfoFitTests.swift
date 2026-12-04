import AppKit
import SwiftUI
import XCTest
import UIModel
@testable import AppKitUI

/// Every hover-card text field, measured with the card's own fonts at real
/// rail widths. `SessionInfoUsageFitTests` only proves the card grows; this
/// proves nothing inside it is cut: each field must fit within the lines the
/// view allows it, and single-line values must fit on one line.
@MainActor
final class SessionInfoFitTests: XCTestCase {

    /// Card widths: the fixed width, plus the narrower widths a small screen
    /// can force (`SessionInfoPlacement.cardWidth`).
    private let widths: [CGFloat] = [
        223, 230, 250, HorizontalPanelLayout.hoverCardWidth,
    ]

    private func size(_ text: String, font: Font, width: CGFloat?) -> CGSize {
        let view = Text(text).font(font).fixedSize(horizontal: width == nil, vertical: true)
        let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading))
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    /// Lines `text` needs when wrapped at `width`, derived from measured heights.
    private func lineCount(_ text: String, font: Font, width: CGFloat) -> Int {
        let oneLine = size("Xg", font: font, width: nil).height
        let wrapped = size(text, font: font, width: width).height
        return Int((wrapped / oneLine).rounded())
    }

    private func contentWidth(_ cardWidth: CGFloat) -> CGFloat {
        cardWidth - 2 * SessionInfoTypography.horizontalPadding
    }

    private func assertFits(
        _ text: String, font: Font, width: CGFloat, lines: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let needed = lineCount(text, font: font, width: width)
        XCTAssertLessThanOrEqual(
            needed, lines, "\"\(text)\" needs \(needed) lines at \(width) pt",
            file: file, line: line)
    }

    func testResetDetailIsNeverCut() throws {
        var components = DateComponents()
        components.year = 2026; components.month = 9; components.day = 23
        components.hour = 0; components.minute = 0
        components.timeZone = TimeZone(identifier: "Europe/Berlin")
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: components))
        let reset = try XCTUnwrap(
            UsageValueFormatter.resetText(
                date, timeZone: TimeZone(identifier: "Europe/Berlin")!))
        XCTAssertEqual(reset, "Zurücksetzung am\u{00A0}23.09. um\u{00A0}00:00\u{00A0}Uhr")
        for width in widths {
            assertFits(
                reset, font: UsageTypography.detail,
                width: contentWidth(width), lines: 2)
        }
    }

    /// Brand rule 11: words in the text face. The hover card's usage rows
    /// draw with the usage overview's faces (`UsageTypography`) directly, so
    /// no detail, hint or Stand line is set in mono (review finding 2026-10-06).
    func testUsageRowsUseTheUsageOverviewFaces() {
        XCTAssertEqual(
            UsageTypography.detail, Font.system(size: 10.5),
            "detail lines use the text face, not mono")
        XCTAssertNotEqual(UsageTypography.detail, Font.system(size: 10.5, design: .monospaced))
    }

    func testTitleChatAndContextFitTheirTwoLines() {
        let chat = PanelViewModel.cappedChatTitle(String(repeating: "Prüfe Hovereffekt ", count: 5))
        let texts: [(String, Font)] = [
            ("ai-session-monitor-release-candidate", SessionInfoTypography.title),
            (chat, SessionInfoTypography.chatTitle),
            ("Mistral Vibe-Konto · Anbieter-Kontingent", SessionInfoTypography.usageContext),
            ("Mistral Vibe · diese Session", SessionInfoTypography.usageContext),
        ]
        for width in widths {
            for (text, font) in texts {
                assertFits(text, font: font, width: contentWidth(width), lines: 2)
            }
        }
    }

    func testMetricValuesFitOnOneLineWhenStacked() {
        let values = [
            "99.9M in · 99.9M out", "999k in · 99.9k out",
            "41,5 % übrig", "100 % übrig", "nicht verfügbar",
        ]
        let labels = ["Erfasste Tokens", "Session-Tokens", "5-Stunden-Limit", "Wochenlimit"]
        for width in widths {
            for text in values {
                XCTAssertLessThanOrEqual(
                    size(text, font: UsageTypography.value, width: nil).width,
                    contentWidth(width), "\"\(text)\" at \(width) pt")
            }
            for text in labels {
                XCTAssertLessThanOrEqual(
                    size(text, font: UsageTypography.label, width: nil).width,
                    contentWidth(width), "\"\(text)\" at \(width) pt")
            }
        }
    }

    func testMetadataValuesFitTheirTwoLines() {
        let values = [
            "Alacritty · ttys012", "Visual Studio Code · 3", "Mistral Vibe", "12h 45m",
            "Claude Code · Opus 4.8", "Codex · GPT-5.5-Codex-Max",
        ]
        for width in widths {
            let labelWidth = SessionInfoTypography.metadataLabelWidth(cardWidth: width)
            let valueWidth = contentWidth(width) - labelWidth - 8
            for text in values {
                assertFits(text, font: SessionInfoTypography.metadata, width: valueWidth, lines: 2)
            }
        }
    }
}
