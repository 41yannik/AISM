import AppKit
import SwiftUI
import XCTest
import UIModel
import DomainCore
@testable import AppKitUI

/// The live hover panel measures SwiftUI after fixing its width. These checks
/// protect the usage footer from being clipped at compact and wide rail sizes.
@MainActor
final class SessionInfoUsageFitTests: XCTestCase {

    private let detail = SessionDetail(lines: [
        (label: "Projekt", value: "AISM"),
        (label: "Chat", value: "Prüfe Anbieter und Inaktivität"),
        (label: "Status", value: "fertig"),
        (label: "Status seit", value: "3m"),
        (label: "KI", value: "Codex"),
        (label: "Sitzung", value: "2h 10m"),
        (label: "Fenster", value: "VS Code"),
    ])

    private func fittedHeight(width: CGFloat, usage: SessionUsagePresentation?) -> CGFloat {
        let controller = NSHostingController(
            rootView: SessionInfoView(
                detail: detail, title: "AISM", usage: usage,
                signalState: .finished, width: width))
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.layoutSubtreeIfNeeded()
        return controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        ).height
    }

    func testTwoQuotaBarsIncreaseMeasuredHeightAtEverySupportedWidth() {
        let quota = SessionUsagePresentation(
            kind: .subscription,
            contextText: "Codex-Konto · Anbieter-Kontingent",
            metrics: [
                SessionUsageMetric(
                    id: "five-hours", label: "5-Stunden-Limit", value: "73 % übrig",
                    detail: "Zurücksetzung am 29.08. um 18:30 Uhr",
                    remainingFraction: 0.73),
                SessionUsageMetric(
                    id: "week", label: "Wochenlimit", value: "41,5 % übrig",
                    detail: "Zurücksetzung am 04.09. um 13:22 Uhr",
                    remainingFraction: 0.415),
            ])

        for width in [HorizontalPanelLayout.hoverCardWidth, 220.0, 290.0, 340.0] {
            let base = fittedHeight(width: width, usage: nil)
            let withQuota = fittedHeight(width: width, usage: quota)
            XCTAssertGreaterThan(withQuota, base + 70, "usage footer clipped at \(width) pt")
            XCTAssertLessThan(withQuota, 600, "unexpected unbounded layout at \(width) pt")
        }
    }

    /// A stale card: two dimmed windows, the refresh hint and the "Stand"
    /// line, built by the same presenter as the usage overview.
    func testStaleQuotaWithHintAndStandLineFitsAtEverySupportedWidth() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let short = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 64, windowMinutes: 300, resetsAt: now.addingTimeInterval(-600)))
        let week = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 31, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)))
        let observedAt = now.addingTimeInterval(-17 * 3_600)
        let metrics = UsageOverviewPresenter.readingMetrics(
            .windows([short, week]), observedAt: observedAt, timeZone: utc, now: now
        )
        .map(SessionUsageMetric.init)
        let fresh = SessionUsagePresentation(
            kind: .subscription, contextText: "Claude Code-Konto", metrics: metrics)
        let stale = SessionUsagePresentation(
            kind: .subscription, contextText: "Claude Code-Konto", metrics: metrics,
            ageText: UsageOverviewPresenter.ageText(
                observedAt: observedAt, now: now, timeZone: utc),
            note: UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
        XCTAssertNotNil(stale.ageText)
        XCTAssertNotNil(stale.note)

        for width in [HorizontalPanelLayout.hoverCardWidth, 220.0, 290.0, 340.0] {
            let base = fittedHeight(width: width, usage: fresh)
            let withFootnotes = fittedHeight(width: width, usage: stale)
            // Hint (two or more lines) plus the Stand line: at least three
            // detail lines are measured, so neither is clipped.
            XCTAssertGreaterThan(
                withFootnotes, base + 30,
                "hint or Stand line clipped at \(width) pt")
            XCTAssertLessThan(withFootnotes, 700, "unexpected unbounded layout at \(width) pt")
        }
    }

    func testTokenRowFitsAtTheMinimumWidthWithoutWidening() {
        let tokens = SessionUsagePresentation(
            kind: .tokens,
            contextText: "Codex · diese Session",
            metrics: [
                SessionUsageMetric(
                    id: "tokens", label: "Tokens", value: "123.4M in · 98.7M out",
                    detail: "Session-Gesamt")
            ])

        let width = HorizontalPanelLayout.hoverCardWidth
        let withTokens = fittedHeight(width: width, usage: tokens)
        XCTAssertGreaterThan(withTokens, fittedHeight(width: width, usage: nil) + 30)
        // 39 + 8 + 132 = 179 pt fits the 204 pt content width, so the row
        // stays one line; the bound still rejects a value split across lines.
        XCTAssertLessThan(
            withTokens, fittedHeight(width: width, usage: nil) + 110,
            "a single token row must not grow past label plus value")
    }
}
