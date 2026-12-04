import AppKit
import SwiftUI
import XCTest
import UIModel
import DomainCore
@testable import AppKitUI

/// The 230 pt hover card (204 pt content): the worst cases must wrap or stack,
/// never shrink, clip or hide a field.
@MainActor
final class SessionInfoCompactCardTests: XCTestCase {
    private let width = HorizontalPanelLayout.hoverCardWidth
    private var content: CGFloat { width - 2 * SessionInfoTypography.horizontalPadding }

    private func detail(status: String, since: String? = nil) -> SessionDetail {
        var lines: [(label: String, value: String)] = [
            (label: "Projekt", value: "AISM"), (label: "Status", value: status),
        ]
        if let since { lines.append((label: "Status seit", value: since)) }
        return SessionDetail(lines: lines)
    }

    private func height(
        _ detail: SessionDetail, usage: SessionUsagePresentation? = nil,
        state: SessionSignalState = .finished, scale: CGFloat = 1
    ) -> CGFloat {
        let view = SessionInfoView(
            detail: detail, title: "AISM", usage: usage,
            signalState: state, width: width)
        let controller = NSHostingController(rootView: view)
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.layoutSubtreeIfNeeded()
        let fitted = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        ).height
        // The same view rendered at the scale must be exactly width x height pixels.
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        if let image = renderer.cgImage {
            XCTAssertEqual(CGFloat(image.width), width * scale, accuracy: 1)
            XCTAssertEqual(CGFloat(image.height), fitted * scale, accuracy: 2 * scale)
        } else {
            XCTFail("render failed")
        }
        return fitted
    }

    private func textSize(_ text: String, font: Font, wrapping: CGFloat? = nil) -> CGSize {
        let hosting = NSHostingView(
            rootView: Text(text).font(font)
                .fixedSize(horizontal: wrapping == nil, vertical: true)
                .frame(width: wrapping, alignment: .leading))
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    private func quota(
        label: String = "5-Stunden-Limit", value: String = "100 % übrig",
        reset: String? = "Zurücksetzung am\u{00A0}23.09. um\u{00A0}00:00\u{00A0}Uhr",
        fraction: Double? = 1, stale: Bool = false,
        context: String = "Claude Code-Konto · Anbieter-Kontingent"
    )
        -> SessionUsagePresentation
    {
        SessionUsagePresentation(
            kind: .subscription, contextText: context,
            metrics: [
                SessionUsageMetric(
                    id: "m", label: label, value: value, detail: reset,
                    remainingFraction: fraction, isStale: stale)
            ])
    }

    func testCardAndContentWidth() {
        XCTAssertEqual(width, 230)
        XCTAssertEqual(content, 204)
    }

    /// Status text wraps to a second line instead of shrinking or truncating.
    func testLongStatusTextsWrapAtMostToTwoLines() {
        let font = Font.system(size: 14.5, weight: .bold)
        let line = textSize("Xg", font: font).height
        let base = height(detail(status: "fertig"))
        for status in [
            "braucht Freigabe · geschätzt", "Limit erreicht · geschätzt",
            "Hintergrundarbeit · geschätzt", "unklar (zuletzt: braucht Freigabe)",
        ] {
            let region = content - 20 - 20 - 10
            let natural = textSize(status, font: font).width
            XCTAssertGreaterThan(natural, region, "fixture must not fit one line: \(status)")
            let grown = height(detail(status: status), state: .needsInput) - base
            XCTAssertGreaterThanOrEqual(grown, line * 0.8, "\(status) must wrap, not shrink")
            XCTAssertLessThanOrEqual(grown, line * 1.3, "\(status) needs more than two lines")
        }
    }

    func testEverySignalStateWithEveryStatusTextStaysBounded() {
        let statuses = [
            "arbeitet", "braucht Freigabe", "braucht Antwort", "braucht Eingabe",
            "Limit erreicht", "unterbrochen", "fertig", "bereit", "Fehler", "unklar",
            "inaktiv", "Hintergrundarbeit",
        ]
        let base = height(detail(status: "fertig", since: "3m"))
        let allStates: [SessionSignalState] = [
            .working, .needsInput, .finished, .idle, .error,
            .uncertain, .inactive, .backgroundActive,
        ]
        XCTAssertEqual(allStates.count, 8)
        for state in allStates {
            for status in statuses {
                for since in ["3m", "12h 45m"] {
                    let h = height(detail(status: status + " · geschätzt", since: since), state: state)
                    XCTAssertGreaterThanOrEqual(h, base - 1)
                    XCTAssertLessThan(h, base + 60, "\(state) \(status) \(since)")
                }
            }
        }
    }

    /// Approval + 100 % übrig + five-hour limit + reset + reserved account/payer line.
    func testCombinedWorstCaseKeepsTheMetricOnOneRowWithoutShrinking() {
        let label = textSize("5-Stunden-Limit", font: UsageTypography.label).width
        let value = textSize("100 % übrig", font: UsageTypography.value).width
        let reset = textSize(
            "Zurücksetzung am\u{00A0}23.09. um\u{00A0}00:00\u{00A0}Uhr",
            font: UsageTypography.detail
        ).width
        let account = textSize(
            "Claude · Arbeit · über API-Schlüssel",
            font: SessionInfoTypography.usageContext
        ).width
        print(
            "P4 combined widths: label \(label) value \(value) row \(label + 8 + value) "
                + "reset \(reset) account \(account) of \(content)")
        XCTAssertLessThanOrEqual(label + 8 + value, content)
        XCTAssertLessThanOrEqual(reset, content)
        XCTAssertLessThanOrEqual(account, content)

        let approval = detail(status: "braucht Freigabe", since: "12h 45m")
        let context = "Claude · Arbeit · über API-Schlüssel"
        let real = height(approval, usage: quota(context: context), state: .needsInput)
        let short = height(
            approval, usage: quota(label: "5 Std.", context: context),
            state: .needsInput)
        XCTAssertEqual(real, short, accuracy: 1, "real label must not force a stacked row")
        for scale in [1.0, 2.0] {
            XCTAssertEqual(
                height(
                    approval, usage: quota(context: context),
                    state: .needsInput, scale: scale), real, accuracy: 1)
        }
        // Reserved account line as a second context line stays within two lines.
        let twoLines = height(
            approval,
            usage: quota(
                context: "Claude Code-Konto · Anbieter-Kontingent\nClaude · Arbeit · über API-Schlüssel"),
            state: .needsInput)
        XCTAssertLessThan(twoLines - real, 20)
    }

    func testDecimalStaleAndUnknownQuotaRowsStayOnOneRow() {
        let reference = height(detail(status: "fertig"), usage: quota(label: "5 Std.", value: "73 % übrig"))
        for (label, value, fraction, stale) in [
            ("5-Stunden-Limit", "99,5 % übrig", 0.995, false),
            ("Wochenlimit", "99,5 % übrig", 0.995, true),
            ("5-Stunden-Limit", "Unbekannt", 0.0, true),
            ("Wochenlimit", "73 % übrig", 0.73, false),
        ] as [(String, String, Double, Bool)] {
            let h = height(
                detail(status: "fertig"),
                usage: quota(
                    label: label, value: value, fraction: fraction, stale: stale))
            XCTAssertEqual(h, reference, accuracy: 1, "\(label) \(value)")
        }
        let unknown = height(
            detail(status: "fertig"),
            usage: quota(
                label: "Rate-Limit", value: "nicht verfügbar", reset: nil, fraction: nil))
        XCTAssertLessThan(unknown, reference)
    }

    func testLongTokenValuesStackInsteadOfClipping() {
        let single = height(
            detail(status: "fertig"),
            usage: SessionUsagePresentation(
                kind: .tokens, contextText: "Codex · diese Session",
                metrics: [SessionUsageMetric(id: "t", label: "Tokens", value: "12k in")]))
        for (label, value) in [
            ("Erfasste Tokens", "99.9M in · 99.9M out"),
            ("Session-Tokens", "999k in · 99.9k out"),
        ] {
            let w =
                textSize(label, font: UsageTypography.label).width
                + 8 + textSize(value, font: UsageTypography.value).width
            XCTAssertGreaterThan(w, content, "\(label) must exceed one row")
            let stacked = height(
                detail(status: "fertig"),
                usage: SessionUsagePresentation(
                    kind: .tokens, contextText: "Codex · diese Session",
                    metrics: [SessionUsageMetric(id: "t", label: label, value: value)]))
            let lineHeight = textSize(value, font: UsageTypography.value).height
            XCTAssertGreaterThanOrEqual(stacked - single, lineHeight * 0.8)
            XCTAssertLessThanOrEqual(stacked - single, lineHeight * 1.5)
        }
    }

    func testValueWiderThanTheCardWrapsInsteadOfClipping() {
        let value = "1.234,56 USD von 5.000,00 USD übrig"
        XCTAssertGreaterThan(textSize(value, font: UsageTypography.value).width, content)
        let one = height(
            detail(status: "fertig"),
            usage: quota(
                label: "Kreditlimit", value: "1 USD", reset: nil, fraction: nil))
        let long = height(
            detail(status: "fertig"),
            usage: quota(
                label: "Kreditlimit", value: value, reset: nil, fraction: nil))
        let lineHeight = textSize("Xg", font: UsageTypography.value).height
        XCTAssertGreaterThanOrEqual(long - one, lineHeight * 1.5, "wrapped to two lines below the label")
    }

    func testMetadataLabelWiderThanItsColumnWrapsInsteadOfShrinking() {
        let label = "Ausführungsumgebung"
        let column = SessionInfoTypography.metadataLabelWidth(cardWidth: width)
        XCTAssertGreaterThan(textSize(label, font: SessionInfoTypography.metadata).width, column)
        var short = detail(status: "fertig").lines
        short.append((label: "Modell", value: "x"))
        var long = detail(status: "fertig").lines
        long.append((label: label, value: "x"))
        let lineHeight = textSize("Xg", font: SessionInfoTypography.metadata).height
        XCTAssertGreaterThanOrEqual(
            height(SessionDetail(lines: long)) - height(SessionDetail(lines: short)),
            lineHeight * 0.8, "the label takes a second line at full size")
    }

    func testHoverPresentationNeverActivatesOrTakesKey() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "No display attached")
        let screen = NSRect(x: 0, y: 70, width: 1280, height: 762)
        let window = SessionInfoWindow(visibleFrame: { screen })
        defer { window.close() }
        let wasActive = NSApp.isActive
        let keyBefore = NSApp.keyWindow
        window.present(
            title: "AISM", detail: detail(status: "braucht Freigabe", since: "3m"),
            usage: quota(), signalState: .needsInput,
            railFrame: NSRect(x: 222, y: 380, width: 199, height: 52), sessionID: "A")
        try await Task.sleep(for: .milliseconds(100))
        let panel = try XCTUnwrap(window.contentScrollView.window)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(panel.isMainWindow)
        XCTAssertEqual(panel.frame.width, 230, accuracy: 1)
        XCTAssertEqual(NSApp.isActive, wasActive, "presenting the hover card must not activate the app")
        XCTAssertTrue(NSApp.keyWindow === keyBefore)
    }
}
