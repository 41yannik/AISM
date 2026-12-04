import XCTest
import SwiftUI
import AppKit
import DomainCore
import UIModel
import AppCore
import InstallerKit
import Persistence
@testable import AppKitUI

/// Renders the real production views to PNG so their appearance can be
/// reviewed without a screen recording, a visible window or a particular Space.
///
/// This is not a snapshot test: nothing is asserted against a stored image,
/// because a pixel baseline would break on every OS font change. It is a
/// harness for human (or agent) review, skipped unless `AISM_RENDER_DIR` is
/// set, so it costs a normal test run nothing.
final class VisualRenderHarnessTests: XCTestCase {

    private var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["AISM_RENDER_DIR"].map(URL.init(fileURLWithPath:))
    }

    @MainActor
    private func write<V: View>(_ view: V, size: NSSize, name: String) throws {
        guard let directory = outputDirectory else { return }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        // A window is required for materials and vibrancy to resolve.
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        window.displayIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            return XCTFail("no bitmap rep for \(name)")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            return XCTFail("no png for \(name)")
        }
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private func row(
        _ id: String, _ state: SessionSignalState, name: String,
        activity: String, duration: String, confidence: String,
        hint: String? = nil, acknowledgeable: Bool = false,
        confidenceValue: Confidence = .exact
    ) -> SessionRowModel {
        SessionRowModel(
            id: id, signalState: state, name: name, providerName: "Claude Code",
            sessionHint: hint, activityLabel: activity, durationText: duration,
            confidenceText: confidence, accessibilityLabel: "\(name), \(activity)",
            canAcknowledge: acknowledgeable, confidence: confidenceValue)
    }

    // MARK: Signal buttons

    @MainActor
    func testRenderSignalButtonsForEveryState() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let states: [(SessionSignalState, String)] = [
            (.working, "arbeitet"), (.needsInput, "wartet"),
            (.finished, "fertig"), (.error, "Fehler"),
            (.idle, "bereit"), (.uncertain, "unklar"),
            (.inactive, "inaktiv"), (.backgroundActive, "Hintergrundarbeit"),
        ]
        for (contrastName, contrast) in [
            ("standard", ContrastMode.standard),
            ("increased", .increased),
        ] {
            for (colourName, withoutColour) in [("colour", false), ("nocolour", true)] {
                let strip = HStack(spacing: 26) {
                    ForEach(Array(states.enumerated()), id: \.offset) { _, entry in
                        VStack(spacing: 8) {
                            SignalButton(
                                style: BeaconStyleFactory.style(
                                    for: entry.0, reduceMotion: true, contrast: contrast,
                                    differentiateWithoutColor: withoutColour),
                                diameter: 42, label: "")
                            Text(entry.1)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                .padding(24)
                .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
                try write(
                    strip, size: NSSize(width: 770, height: 110),
                    name: "beacons-\(contrastName)-\(colourName)")
            }
        }
    }

    /// The opt-in symbol presentation, still frames only: large for the shapes,
    /// at the rail's own size for legibility, and inside the mixed panel.
    @MainActor
    func testRenderSignalSymbolsForEveryState() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let states: [(SessionSignalState, String)] = [
            (.working, "arbeitet"), (.needsInput, "wartet"),
            (.finished, "fertig"), (.error, "Fehler"),
            (.idle, "bereit"), (.uncertain, "unklar"),
            (.inactive, "inaktiv"), (.backgroundActive, "Hintergrundarbeit"),
        ]
        for (sizeName, diameter, width, height) in [
            ("large", CGFloat(42), CGFloat(960), CGFloat(110)),
            ("rail", 10, 420, 60),
        ] {
            let strip = HStack(spacing: diameter > 20 ? 26 : 10) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, entry in
                    VStack(spacing: 8) {
                        SignalButton(
                            style: BeaconStyleFactory.style(for: entry.0, reduceMotion: true),
                            diameter: diameter, label: "",
                            symbol: SignalSymbolFactory.spec(for: entry.0, reduceMotion: true))
                        Text(entry.1)
                            .font(.system(size: diameter > 20 ? 10.5 : 8))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            .environment(\.signalPresentation, .symbol)
            .padding(24)
            .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
            try write(
                strip, size: NSSize(width: width, height: height),
                name: "symbols-\(sizeName)")
        }

        let rows = [
            row(
                "1", .working, name: "AISM", activity: "arbeitet",
                duration: "4m", confidence: "exakt"),
            row(
                "2", .needsInput, name: "Pacific", activity: "braucht Freigabe",
                duration: "2m", confidence: "exakt", acknowledgeable: true),
            row(
                "3", .finished, name: "Videoediting", activity: "fertig",
                duration: "12m", confidence: "exakt", acknowledgeable: true),
            row(
                "4", .uncertain, name: "OperatingSystem", activity: "unklar",
                duration: "48m", confidence: "veraltet", confidenceValue: .unknown),
            row(
                "5", .backgroundActive, name: "Fernweh", activity: "Hintergrund",
                duration: "42m", confidence: "exakt"),
        ]
        let panelWidth = HorizontalPanelLayout.size(
            sessionCount: rows.count, maximumWidth: 2000
        ).width
        try write(
            PanelPreviewView(rows: rows).environment(\.signalPresentation, .symbol),
            size: NSSize(width: panelWidth, height: HorizontalPanelLayout.height),
            name: "panel-symbols")
    }

    /// Two tiers, photographed: exact and heuristic must be indistinguishable
    /// (a coloured dot always means vouched live status), while unknown drops
    /// to the grey dot. The picture is what proves the drop is visible; the
    /// sameness of the first two is pinned in BeaconStyleFactoryTests.
    @MainActor
    func testRenderConfidenceLadder() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let ladder = HStack(spacing: 34) {
            ForEach([Confidence.exact, .heuristic, .unknown], id: \.rawValue) { confidence in
                VStack(spacing: 8) {
                    SignalButton(
                        style: BeaconStyleFactory.style(
                            for: .working, confidence: confidence,
                            reduceMotion: true),
                        diameter: 42, label: "")
                    Text(confidence.rawValue)
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.75))
                }
            }
        }
        .padding(24)
        .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
        try write(ladder, size: NSSize(width: 360, height: 110), name: "confidence-ladder")
    }

    // MARK: Panel

    @MainActor
    func testRenderPanelWithMixedSessions() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let rows = [
            row(
                "1", .working, name: "AISM", activity: "arbeitet",
                duration: "4m", confidence: "exakt"),
            row(
                "2", .needsInput, name: "Pacific", activity: "braucht Freigabe",
                duration: "2m", confidence: "exakt", acknowledgeable: true),
            row(
                "3", .finished, name: "Videoediting", activity: "fertig",
                duration: "12m", confidence: "geschätzt", acknowledgeable: true,
                confidenceValue: .heuristic),
            row(
                "4", .uncertain, name: "OperatingSystem", activity: "unklar",
                duration: "48m", confidence: "veraltet", confidenceValue: .unknown),
            row(
                "5", .inactive, name: "Fernweh", activity: "inaktiv",
                duration: "42m", confidence: "exakt"),
        ]
        let width = HorizontalPanelLayout.size(sessionCount: rows.count, maximumWidth: 2000).width
        try write(
            PanelPreviewView(rows: rows),
            size: NSSize(width: width, height: HorizontalPanelLayout.height),
            name: "panel-mixed")
    }

    @MainActor
    func testRenderPanelWithTwoSessionsInOneProject() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let rows = [
            row(
                "1", .working, name: "AISM · 1", activity: "arbeitet",
                duration: "1m", confidence: "geschätzt", confidenceValue: .heuristic),
            row(
                "2", .finished, name: "AISM · 2", activity: "fertig",
                duration: "7h 12m", confidence: "geschätzt",
                acknowledgeable: true, confidenceValue: .heuristic),
        ]
        let width = HorizontalPanelLayout.size(sessionCount: rows.count, maximumWidth: 2000).width
        try write(
            PanelPreviewView(rows: rows),
            size: NSSize(width: width, height: HorizontalPanelLayout.height),
            name: "panel-duplicates")
    }

    /// Manual resizing has a session-aware floor. The narrow render contains
    /// three sessions and therefore must still show all three signals.
    @MainActor
    func testRenderRailAtItsSizeBounds() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let many = (1...HorizontalPanelLayout.referenceSessionCount).map { index in
            row(
                "\(index)", index.isMultiple(of: 2) ? .working : .finished,
                name: "Projekt-\(index)", activity: "arbeitet", duration: "\(index)m",
                confidence: "exakt")
        }
        let wide = HorizontalPanelLayout.size(sessionCount: many.count, maximumWidth: 3000).width
        try write(
            PanelPreviewView(rows: many),
            size: NSSize(width: wide, height: HorizontalPanelLayout.height),
            name: "rail-eight-slots")

        // The floor a user can drag to: header controls and one chip must survive.
        let compactRows = Array(many.prefix(3))
        try write(
            PanelPreviewView(rows: compactRows),
            size: HorizontalPanelLayout.userMinimumSize(
                sessionCount: compactRows.count),
            name: "rail-user-minimum")
    }

    /// The signal at the size the panel actually draws it.
    ///
    /// The accessibility ring patterns were designed and reviewed at 42 points.
    /// A chip's dot is 9. Whether a dash pattern still resolves there decides
    /// whether "Ohne Farbe unterscheiden" does anything in the panel at all.
    ///
    /// The environment values themselves (`colorSchemeContrast`,
    /// `accessibilityReduceTransparency`) are read-only and cannot be injected,
    /// so the panel chrome under those settings stays a live check.
    @MainActor
    func testRenderSignalAtPanelSize() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let states: [SessionSignalState] = [
            .working, .needsInput, .finished, .error, .idle, .uncertain, .inactive,
            .backgroundActive,
        ]
        for (name, withoutColour) in [("colour", false), ("nocolour", true)] {
            let strip = HStack(spacing: 22) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                    SignalButton(
                        style: BeaconStyleFactory.style(
                            for: state, reduceMotion: true,
                            differentiateWithoutColor: withoutColour),
                        diameter: 9, label: ""
                    )
                    .frame(width: 18, height: 18)
                }
            }
            .padding(16)
            .background(Color(red: 5 / 255, green: 5 / 255, blue: 5 / 255))
            try write(
                strip, size: NSSize(width: 305, height: 50),
                name: "chip-signal-\(name)")
        }
    }

    /// Long values must not push the window past its width, and a hook-only
    /// session legitimately has no start time: the line is absent, not invented.
    @MainActor
    func testRenderHoverInfoEdgeCases() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let long = SessionDetail(lines: [
            ("Status", "braucht Freigabe"),
            ("Status seit", "3m"),
            ("Projekt", "sehr-langer-projektname-der-nicht-passt"),
            ("Chat", "Sehr langer Chat-Titel der in der Hover-Karte abgeschnitten wird"),
            ("KI", "Claude Code"),
            ("Sitzung", "31h 4m"),
        ])
        let quota = SessionUsagePresentation(
            kind: .subscription,
            contextText: "Claude-Code-Konto · Anbieter-Kontingent",
            metrics: [
                SessionUsageMetric(
                    id: "5h", label: "5-Stunden-Limit", value: "73 % übrig",
                    detail: "Zurücksetzung am 28.08. um 18:30 Uhr",
                    remainingFraction: 0.73),
                SessionUsageMetric(
                    id: "7d", label: "Wochenlimit", value: "41,5 % übrig",
                    detail: "Zurücksetzung am 02.09. um 09:00 Uhr",
                    remainingFraction: 0.415),
            ])
        try write(
            SessionInfoView(
                detail: long, title: "sehr-langer-projektname-der-nicht-passt",
                usage: quota, signalState: .needsInput),
            size: NSSize(width: 340, height: 400), name: "hover-info-long")

        // The one-signal rail is the narrowest real owner of this card. Render
        // at that exact width and at the production fitting height so the
        // aligned layout cannot hide clipping behind the old 220 pt floor.
        let compactWidth = HorizontalPanelLayout.absoluteMinimumWidth
        let compact = SessionInfoView(
            detail: long, title: "sehr-langer-projektname-der-nicht-passt",
            usage: quota, signalState: .needsInput, width: compactWidth)
        let controller = NSHostingController(rootView: compact)
        controller.view.setFrameSize(NSSize(width: compactWidth, height: 1))
        controller.view.layoutSubtreeIfNeeded()
        let compactSize = controller.sizeThatFits(
            in: NSSize(width: compactWidth, height: .greatestFiniteMagnitude))
        try write(compact, size: compactSize, name: "hover-info-compact-aligned")

        // No Chat line: header shows project only (missing title omits the secondary line).
        let hookOnly = SessionDetail(lines: [
            ("Status", "fertig"),
            ("Status seit", "12m"),
            ("Projekt", "proj"),
            ("KI", "Claude Code"),
            ("Sitzung", "12m"),
        ])
        try write(
            SessionInfoView(detail: hookOnly, title: "proj", signalState: .finished),
            size: NSSize(width: 340, height: 168), name: "hover-info-hook-only")
    }

    /// Exact content from the reported clipped AISM hover card. Render at the
    /// production fitting height so a one-line compression or stale fixed
    /// window height remains visible in the review artifact.
    @MainActor
    func testRenderReportedAISMHoverInfo() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let detail = SessionDetail(lines: [
            ("Projekt", "AISM"),
            ("Chat", "Prüfe Ist-Zustand und Huereffekt"),
            ("Status", "fertig"),
            ("Status seit", "1m"),
            ("KI", "Codex"),
            ("Sitzung", "11m"),
            ("Fenster", "VS Code"),
        ])
        let width = HorizontalPanelLayout.hoverCardWidth
        let view = SessionInfoView(
            detail: detail, title: "AISM", signalState: .finished, width: width)
        let controller = NSHostingController(rootView: view)
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.invalidateIntrinsicContentSize()
        controller.view.needsLayout = true
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude))
        try write(view, size: size, name: "hover-info-reported-aism")
    }

    /// The fixed 230 pt card with the longest real content: a long project
    /// and chat title, subscription rows with reset lines and the provider's
    /// own cost row.
    @MainActor
    func testRenderHoverCardAtTheFixedWidth() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let detail = SessionDetail(lines: [
            ("Projekt", "Orchestrator-Workspace-Mit-Langem-Namen"),
            ("Chat", "Analysiere Cursor, Conductor, Superset-Workspaces und die Rollout-Abnahme"),
            ("Status", "Hintergrundarbeit"), ("Status seit", "34m"),
            ("KI", "Grok"), ("Sitzung", "2 Std."), ("Fenster", "VS Code"),
        ])
        let usage = SessionUsagePresentation(
            kind: .tokens, contextText: "Grok · diese Session",
            metrics: [
                SessionUsageMetric(
                    id: "tokens", label: "Session-Tokens",
                    value: "12,4k in · 3,1k out",
                    detail: "Seit Sitzungsstart, inkl. übernommenem Verlauf"),
                SessionUsageMetric(
                    id: "cost", label: "Kosten (laut Grok)", value: "0,42 USD",
                    detail: "Seit Sitzungsstart, inkl. übernommenem Verlauf"),
                SessionUsageMetric(
                    id: "limit", label: "Rate-Limit", value: "Erreicht",
                    detail: "Stand 14:32"),
                SessionUsageMetric(
                    id: "quota-300", label: "5 Std.", value: "41 % übrig",
                    detail: "Zurücksetzung am 12.10., 14:30",
                    remainingFraction: 0.41),
            ])
        let width = HorizontalPanelLayout.hoverCardWidth
        let view = SessionInfoView(
            detail: detail, title: "Orchestrator", usage: usage,
            signalState: .finished, width: width)
        let controller = NSHostingController(rootView: view)
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude))
        try write(view, size: size, name: "hover-card-fixed-width-long-content")
    }

    /// The hover card with the usage overview's stale reading: a 5-hour
    /// window past its reset ("Unbekannt", empty dimmed bar), a dimmed weekly
    /// window, the refresh hint and the "Stand" line (owner request
    /// 2026-10-06: the hover equals the usage panel).
    @MainActor
    func testRenderHoverCardWithStaleUsageLikeThePanel() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let now = Date()
        let short = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 64, windowMinutes: 300, resetsAt: now.addingTimeInterval(-3_600)))
        let week = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 31, windowMinutes: 10_080,
                resetsAt: now.addingTimeInterval(3 * 86_400)))
        let observedAt = now.addingTimeInterval(-17 * 3_600)
        let usage = SessionUsagePresentation(
            kind: .subscription, contextText: "Claude Code-Konto",
            metrics: UsageOverviewPresenter.readingMetrics(
                .windows([short, week]), observedAt: observedAt,
                timeZone: .current, now: now
            ).map(SessionUsageMetric.init),
            ageText: UsageOverviewPresenter.ageText(
                observedAt: observedAt, now: now, timeZone: .current),
            note: UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
        let detail = SessionDetail(lines: [
            ("Projekt", "AISM"), ("Status", "arbeitet"), ("Status seit", "2m"),
            ("KI", "Claude Code"), ("Sitzung", "1h 12m"),
        ])
        let width = HorizontalPanelLayout.hoverCardWidth
        let view = SessionInfoView(
            detail: detail, title: "AISM", usage: usage, signalState: .working, width: width)
        let controller = NSHostingController(rootView: view)
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude))
        try write(view, size: size, name: "hover-card-stale-usage")
    }

    /// The worst case for the clipped tail: placement hangs the card
    /// rail-adjacent from the screen edge when it fits on neither side, so the
    /// content must stay bounded at the fixed card width. Longest real
    /// content in each capped block is rendered at the production height cap
    /// for visual review.
    @MainActor
    func testRenderHoverInfoAtMinimumRailWidth() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let detail = SessionDetail(lines: [
            ("Projekt", "Orchestrator"),
            ("Chat", "Analysiere Cursor, Conductor, Superset-Workspaces und die Rollout-Abnahme"),
            ("Status", "Hintergrundarbeit"), ("Status seit", "34m"),
            ("KI", "Claude Code"), ("Sitzung", "2h 11m"), ("Fenster", "VS Code"),
        ])
        let usage = SessionUsagePresentation(
            kind: .subscription,
            contextText: "Konto · Kontingent",
            metrics: [
                SessionUsageMetric(
                    id: "m1", label: "5 Std.", value: "73 % übrig",
                    detail: "Zurücksetzung am 28.08. um 18:30 Uhr",
                    remainingFraction: 0.73),
                SessionUsageMetric(
                    id: "m2", label: "7 Tage", value: "41,5 % übrig",
                    detail: "Zurücksetzung am 02.09. um 09:00 Uhr",
                    remainingFraction: 0.415),
            ])
        try write(
            SessionInfoView(
                detail: detail, title: "Orchestrator", usage: usage,
                signalState: .backgroundActive, width: 199),
            size: NSSize(width: 199, height: 560), name: "hover-info-min-width")
    }

    /// The expanded board, which the compact rail cannot show: empty, mixed
    /// across every signal state, and with an activity feed running.
    ///
    /// This is the real `SessionBoardView`, not a rebuilt approximation of it.
    /// That is only possible because the view takes a projected snapshot rather
    /// than reaching into an `AppModel`.
    @MainActor
    func testRenderSessionBoard() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let size = NSSize(
            width: SessionBoardLayout.width, height: SessionBoardLayout.height)

        try write(
            SessionBoardView(
                snapshot: .empty, emptyState: .noSessions,
                animates: false, actions: .inert),
            size: size, name: "board-empty")

        let mixed = SessionBoardProjection.snapshot(rows: boardSampleRows())
        try write(
            SessionBoardView(
                snapshot: mixed, emptyState: nil,
                animates: false, actions: .inert),
            size: size, name: "board-mixed")

    }

    /// One session per signal state, so the legend shows a count on every line
    /// and the table shows every status colour at once.
    private func boardSampleRows() -> [SessionRowModel] {
        let states: [(SessionSignalState, String, String, String)] = [
            (.working, "AISM", "arbeitet", "VS Code"),
            (.needsInput, "Pacific", "wartet auf Eingabe", "Cursor"),
            (.finished, "Relay", "fertig", "Terminal · ttys004"),
            (.error, "Atlas", "Fehler", "iTerm"),
            (.uncertain, "Nordwind", "unklar", "kein Fenster"),
            (.inactive, "Fernweh", "inaktiv", "Terminal · ttys006"),
            (.backgroundActive, "Boreas", "Hintergrundarbeit", "VS Code"),
        ]
        return states.enumerated().map { index, entry in
            let (state, name, activity, window) = entry
            return SessionRowModel(
                id: "s\(index)",
                signalState: state,
                name: name,
                providerName: [
                    "Claude", "Codex", "Gemini", "Kimi",
                    "Qwen", "Codex", "Claude",
                ][index],
                activityLabel: activity,
                durationText: [
                    "4m", "12m", "2m", "38m", "1h 5m", "22m", "3h",
                ][index],
                confidenceText: "exakt",
                accessibilityLabel: "\(name), \(activity)",
                canAcknowledge: false,
                confidence: .exact,
                detail: SessionDetail(lines: []),
                windowLabel: window)
        }
    }

    /// The header carries the title at the leading edge and expand, settings
    /// and close as one trailing group — at full width and at the content floor.
    @MainActor
    func testRenderHeader() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let rows = [
            row(
                "1", .working, name: "AISM", activity: "arbeitet", duration: "4m",
                confidence: "exakt"),
            row(
                "2", .finished, name: "Pacific", activity: "fertig", duration: "2m",
                confidence: "exakt"),
        ]
        let size = HorizontalPanelLayout.size(sessionCount: rows.count, maximumWidth: 2_000)
        try write(PanelPreviewView(rows: rows), size: size, name: "header-floating")
        // At the content floor the full title and controls still fit; on a
        // narrower screen ViewThatFits may use the short title instead.
        try write(
            PanelPreviewView(rows: rows),
            size: HorizontalPanelLayout.userMinimumSize(
                sessionCount: rows.count),
            name: "header-narrow")
        try write(
            PanelPreviewView(rows: rows, showsExpand: true),
            size: size, name: "header-expand")
        let manyRows = (0..<HorizontalPanelLayout.overviewMaxVisibleSlots).map { index in
            row(
                "many-\(index)", .working, name: "AISM", activity: "arbeitet",
                duration: "4m", confidence: "exakt")
        }
        try write(
            PanelPreviewView(rows: manyRows, showsExpand: true),
            size: HorizontalPanelLayout.size(
                sessionCount: manyRows.count, maximumWidth: 2_000),
            name: "header-expand-many-sessions")
        try write(
            PanelPreviewView(rows: rows, showsCollapse: true),
            size: NSSize(width: 760, height: HorizontalPanelLayout.height),
            name: "header-collapse-trailing")
    }

    /// The first thing a new user sees, and the states that say why no status
    /// is arriving. None of them had ever been looked at.
    @MainActor
    func testRenderEmptyStates() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let kinds: [(EmptyStateKind, String)] = [
            (.noSessions, "none"),
            (.stateRecovered, "state-recovered"),
            (.hooksMissing, "hooks-missing"),
            (.hooksDisabledGlobally, "hooks-disabled"),
            (.integrationPointsElsewhere, "integration-points-elsewhere"),
            (.integrationBrokenTarget, "integration-broken-target"),
            (.hostDegraded, "host-degraded"),
        ]
        // Each state is rendered in the box the panel gives it: "Keine
        // Sessions" in the rail's own size, every problem state in the card.
        for (kind, name) in kinds {
            let window = HorizontalPanelLayout.emptyStateSize(for: kind)
            try write(
                PanelPreviewView(rows: [], emptyState: kind),
                size: NSSize(width: window.width, height: window.height),
                name: "empty-\(name)")
        }
    }

    /// Principal and health accessory are rendered independently, matching the
    /// two-window production composition. The principal must stay unchanged.
    @MainActor
    func testRenderRailWithHealthBanner() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let rows = [
            row(
                "1", .working, name: "AISM", activity: "arbeitet", duration: "4m",
                confidence: "exakt"),
            row(
                "2", .finished, name: "Pacific", activity: "fertig", duration: "2m",
                confidence: "exakt"),
        ]
        let principalSize = HorizontalPanelLayout.size(
            sessionCount: rows.count, maximumWidth: 2_000)
        try write(
            PanelPreviewView(rows: rows), size: principalSize,
            name: "rail-with-health-accessory-principal")
        for kind in EmptyStateKind.all where kind.indicatesDeadTracking {
            let banner = try XCTUnwrap(
                HealthBannerPresentation(kind: kind, scope: .globalTrackingLoss))
            let content = PanelAccessoryContent.health(banner)
            try write(
                PanelAccessoryView(content: content, actions: .inert),
                size: content.preferredSize,
                name: "accessory-health-\(kind)")
        }
        let scoped = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hooksDisabledGlobally, scope: .providerScopedLoss))
        let scopedContent = PanelAccessoryContent.health(scoped)
        try write(
            PanelAccessoryView(content: scopedContent, actions: .inert),
            size: scopedContent.preferredSize,
            name: "accessory-health-hooks-disabled-provider-scoped")
    }

    /// Navigation feedback also lives in the accessory window and cannot
    /// resize the principal rail.
    @MainActor
    func testRenderRailWithFeedbackToast() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let rows = [
            row(
                "1", .working, name: "AISM", activity: "arbeitet", duration: "4m",
                confidence: "exakt"),
            row(
                "2", .finished, name: "Pacific", activity: "fertig", duration: "2m",
                confidence: "exakt"),
        ]
        let feedback = NavigationFeedback(
            message: "Mehrere Fenster passen – Projektzuordnung nicht eindeutig",
            cause: .ambiguous,
            primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k"))
        let size = HorizontalPanelLayout.size(
            sessionCount: rows.count, maximumWidth: 2_000)
        try write(
            PanelPreviewView(rows: rows), size: size,
            name: "rail-with-feedback-accessory-principal")
        let content = PanelAccessoryContent.navigation(feedback)
        try write(
            PanelAccessoryView(content: content, actions: .inert),
            size: content.preferredSize,
            name: "accessory-navigation-feedback")
    }

    /// The hover window: the one place that shows several facts at once.
    @MainActor
    func testRenderHoverInfoWindow() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let detail = SessionDetail(lines: [
            ("Status", "arbeitet"),
            ("Status seit", "4m"),
            ("Projekt", "AISM"),
            ("Chat", "Refactor hover card"),
            ("KI", "Claude Code"),
            ("Sitzung", "2h 11m"),
            ("Fenster", "VS Code"),
        ])
        try write(
            SessionInfoView(detail: detail, title: "AISM · 1", signalState: .working),
            size: NSSize(width: 340, height: 200), name: "hover-info")
    }

    // MARK: Settings

    /// The settings pages shipped two visible defects no test had seen:
    /// content clipped without a way to scroll to it, and a window gray that
    /// did not match the panel. Every tab is photographed on the panel's
    /// near-black now.
    @MainActor
    func testRenderSettingsTabs() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settings-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The relay probe checks the filesystem: without an executable behind
        // the installed command the page would render the broken-target state.
        let relay = directory.appendingPathComponent("aism").path
        // `createFile` reports failure by returning false, not by throwing, so
        // the `try` here was decoration and a failed write went unnoticed.
        XCTAssertTrue(FileManager.default.createFile(atPath: relay, contents: Data()))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: relay)

        let model = SettingsModel(
            settingsURL: directory.appendingPathComponent("settings.json"),
            relayInvocation: RelayInvocation(executable: relay),
            settingsStore: SettingsStore(backing: SettingsRenderKeyValueStore()),
            loginStart: LoginStartModel(control: SettingsRenderLoginItem()),
            onHotkeyChanged: { _ in .success },
            providerIntegrations: {
                [
                    ProviderIntegrationResult(
                        provider: "claude-code", state: .configured,
                        detectedVersion: "2.1.223", capabilities: ["hooks"]),
                    ProviderIntegrationResult(
                        provider: "codex", state: .configured,
                        detectedVersion: "0.144.1", capabilities: ["hooks", "otel"]),
                    ProviderIntegrationResult(
                        provider: "gemini-cli", state: .notDetected),
                    ProviderIntegrationResult(
                        provider: "grok", state: .missing,
                        detectedVersion: "0.9.4", capabilities: ["hooks"]),
                    ProviderIntegrationResult(
                        provider: "kimi-code", state: .configured,
                        detectedVersion: "1.7.0", capabilities: ["hooks"]),
                    ProviderIntegrationResult(
                        provider: "qwen-code", state: .configured,
                        detectedVersion: "0.4.1", capabilities: ["hooks"]),
                    ProviderIntegrationResult(
                        provider: "opencode", state: .configured,
                        detectedVersion: "1.2.3", capabilities: ["plugin"]),
                ]
            })
        model.installHooks()
        let ax = AXSettingsModel(isTrusted: { true }, onTrustChanged: {})
        ax.poll()
        let product = ProductIdentity(
            version: "0.1.0", build: "1",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta",
            sourceRevision: "274819b66f83", sourceState: .clean)

        // Each page at the detail column's width, and the whole window with
        // its sidebar, in both appearances.
        let pageSize = NSSize(
            width: SettingsWindowLayout.windowWidth - SettingsWindowLayout.sidebarIdealWidth,
            height: SettingsWindowLayout.windowHeight)
        let accounts = makeOfflineAccountsModel()
        let actions = SettingsActions(clearSessionData: { true })
        let stateURL = directory.appendingPathComponent("state.json")
        // A page alone has no window behind it; the glass the window draws
        // has to be added here, or the page renders transparent.
        func page<V: View>(_ view: V) -> some View {
            view.frame(width: pageSize.width, height: pageSize.height)
                .glassWindowBackground()
        }
        try write(
            page(
                GeneralSettingsPage(
                    model: model, loginStart: model.loginStart,
                    actions: actions)),
            size: pageSize, name: "settings-general")
        try write(
            page(ProvidersSettingsPage(model: model, accounts: accounts)),
            size: pageSize, name: "settings-providers")
        for (granted, name) in [(true, "granted"), (false, "denied")] {
            try write(
                page(
                    PermissionsSettingsPage(
                        ax: ax,
                        screenRecording: ScreenRecordingSettingsModel(preflight: { granted }),
                        loginStart: model.loginStart, actions: actions)),
                size: pageSize, name: "settings-permissions-\(name)")
        }
        try write(
            page(PrivacySettingsPage(model: model, stateURL: stateURL, actions: actions)),
            size: pageSize, name: "settings-privacy")
        try write(
            page(AboutSettingsPage(product: product, actions: actions)),
            size: pageSize, name: "settings-about")
        let windowSize = NSSize(
            width: SettingsWindowLayout.windowWidth,
            height: SettingsWindowLayout.windowHeight)
        for scheme in [ColorScheme.light, .dark] {
            try write(
                SettingsView(
                    model: model, accounts: accounts, loginStart: model.loginStart,
                    ax: ax, screenRecording: ScreenRecordingSettingsModel(preflight: { true }),
                    product: product, stateURL: stateURL, actions: actions
                )
                .frame(width: windowSize.width, height: windowSize.height)
                .preferredColorScheme(scheme),
                size: windowSize, name: "settings-window-\(scheme == .light ? "light" : "dark")")
        }
    }

    // MARK: Onboarding

    /// The onboarding window's progress capsules, primary action and granted
    /// marks in the window green (operator decision 2026-10-06), on every
    /// step and with the permissions both missing and granted.
    @MainActor
    func testRenderOnboardingHeader() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let size = OnboardingWindowLayout.preferredContentSize
        let cases: [(OnboardingFixture, String)] = [
            (OnboardingFixture(step: .welcome), "onboarding-welcome"),
            (OnboardingFixture(step: .tools), "onboarding-tools"),
            (OnboardingFixture(step: .features), "onboarding-features-missing"),
            (
                OnboardingFixture(
                    step: .features, axGranted: true, screenGranted: true,
                    login: .enabled), "onboarding-features-granted"
            ),
        ]
        for (fixture, name) in cases {
            try write(
                fixture.view.frame(width: size.width, height: size.height),
                size: size, name: name)
        }
    }

    // MARK: Diagnostics

    /// The diagnostics window's first-ever photograph: it used to be 440 pt
    /// wide with a 170 pt label column, so a relay path or a backup file name
    /// truncated in the middle of the string the row exists to show, with no
    /// way to reach the rest — the moment something is broken is exactly the
    /// moment the value IS the diagnosis. Deliberately includes the longest
    /// real content this window shows: an installed-elsewhere relay path, a
    /// UUID-suffixed backup file name, and the `invalidSessionsDropped`
    /// recovery reason from the migration repair.
    @MainActor
    func testRenderDiagnostics() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let now = Date(timeIntervalSince1970: 1_754_000_000)
        let diagnostics = DiagnosticsModel(
            accessibilityTrusted: true, hooksInstalled: true,
            socketPath: "/Users/example/.config/ai-session-monitor/events.sock",
            listening: true, acceptedEvents: 482, droppedEvents: 0,
            lastEventAt: now.addingTimeInterval(-4), lastSocketError: nil,
            hotkeyStatus: .registered, signing: .locallySigned,
            sourceRevision: "1603b52f3632920f8d2e168727fe1b826a34ad41", sourceState: .clean)
        let health = HealthSnapshot(
            persistence: .degraded, persistenceDetail: "invalidSessionsDropped",
            hooks: .complete, missingHookEvents: [],
            integration: .pointsElsewhere,
            installedRelayPath:
                "/Users/example/Library/Application Support/AISessionMonitor/dist/aism-relay-old",
            loginStart: .enabled,
            lastRepair: RepairNotice(
                at: now.addingTimeInterval(-3_600), repaired: true, reason: nil,
                backupFileName: "state.repaired-9C3F9B9E-7C2E-4C1A-8C3B-1B7C9E7C6D5A.json"),
            recovery: "invalidSessionsDropped")
        let sections = DiagnosticsProjection.sections(
            diagnostics: diagnostics,
            fusion: FusionDiagnostics(
                suppressedOverrides: 2, decayedStatuses: 0, expiredBindings: 0,
                activeConflicts: 1, observedSensors: 7),
            navigationOutcomes: NavigationOutcomeSummary(records: []),
            rolloutMode: .shadow,
            shadow: ShadowFusionDiagnostics(
                comparedSessions: 12, activityDifferences: 1, confidenceDifferences: 0,
                lifecycleDifferences: 0, conflictDifferences: 1),
            telemetry: TelemetryDiagnostics(
                acceptedRequests: 40, rejectedRequests: 0, parserErrors: 0,
                acceptedEvents: 118, lastSuccessfulObservation: now, lastError: nil),
            providerIntegrations: [
                ProviderIntegrationResult(
                    provider: "claude-code", state: .configured,
                    detectedVersion: "2.1.223", capabilities: ["hooks"],
                    lastSuccessfulObservation: now, observedSensors: 4,
                    channels: [
                        ProviderChannelHealth(
                            channel: .hooks, state: .observed,
                            lastObservedAt: now, evidenceCount: 4)
                    ]),
                ProviderIntegrationResult(
                    provider: "codex", state: .configured,
                    detectedVersion: "codex-cli 0.144.1", capabilities: ["hooks", "otel"],
                    lastSuccessfulObservation: now, observedSensors: 3,
                    channels: [
                        ProviderChannelHealth(
                            channel: .hooks, state: .configuredUnverified, evidenceCount: 0),
                        ProviderChannelHealth(
                            channel: .otel, state: .missing, reason: .receiverUnavailable),
                        ProviderChannelHealth(
                            channel: .controlledRuntime, state: .unavailable),
                    ]),
            ],
            health: health,
            axHostLines: [
                HostStatusLine(label: "VS Code", value: "3 Fenster, 1 eindeutig"),
                HostStatusLine(label: "Terminal", value: "1 Fenster"),
            ],
            now: now)
        try write(
            DiagnosticsSectionsView(sections: sections, onRefresh: {}, onCopy: {}, onSave: {})
                .frame(width: SettingsWindowLayout.width, height: DiagnosticsWindowLayout.height)
                .background(PanelPalette.void)
                .preferredColorScheme(.dark),
            size: NSSize(width: SettingsWindowLayout.width, height: DiagnosticsWindowLayout.height),
            name: "diagnostics")
    }

    // MARK: Menu bar

    /// The drawn glyph at fixed 2x and 3x
    /// on a 22 pt menu-bar strip, next to SF Symbols at the 13 pt the status
    /// item uses for its blind-state symbol. Bitmaps are created at the given
    /// density, so the output does not follow the screen's backing scale.
    @MainActor
    func testRenderMenuBarGlyphAtTwoAndThreeTimes() throws {
        guard let directory = outputDirectory else {
            throw XCTSkip("set AISM_RENDER_DIR to render")
        }
        let symbols = ["wifi", "battery.75percent", "circle.lefthalf.filled"].compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        }
        XCTAssertEqual(symbols.count, 3)
        let glyph = SessionMonitorIconRenderer.image()
        for (mode, background, foreground) in [
            ("dark", NSColor(white: 0.13, alpha: 1), NSColor.white),
            ("light", NSColor(white: 0.96, alpha: 1), NSColor.black),
        ] {
            for scale: CGFloat in [2, 3] {
                let suffix = "\(mode)@\(Int(scale))x"
                try writeStrip(
                    [glyph], background: background, foreground: foreground,
                    scale: scale,
                    to: directory.appendingPathComponent(
                        "menubar-glyph-\(suffix).png"))
                try writeStrip(
                    [glyph] + symbols, background: background, foreground: foreground,
                    scale: scale,
                    to: directory.appendingPathComponent(
                        "menubar-strip-\(suffix).png"))
            }
        }
    }

    /// Lays the images out left to right, centred in a 22 pt bar, tinted like
    /// template images in the menu bar.
    private func writeStrip(
        _ images: [NSImage], background: NSColor, foreground: NSColor,
        scale: CGFloat, to url: URL
    ) throws {
        let spacing: CGFloat = 8
        let height: CGFloat = 22
        let width = images.reduce(spacing) { $0 + $1.size.width + spacing }
        let size = NSSize(width: width.rounded(.up), height: height)
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        background.setFill()
        NSRect(origin: .zero, size: size).fill()
        var x = spacing
        for image in images {
            let tinted = NSImage(size: image.size, flipped: false) { rect in
                image.draw(in: rect)
                foreground.setFill()
                rect.fill(using: .sourceAtop)
                return true
            }
            let y = ((height - image.size.height) / 2 * scale).rounded() / scale
            tinted.draw(in: NSRect(x: x, y: y, width: image.size.width, height: image.size.height))
            x += image.size.width + spacing
        }
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    // MARK: Glass

    /// The tint floor made visible: the same signals over a bright backdrop at
    /// 0.60 (below the floor), the floor, the standard and the old 0.96.
    @MainActor
    func testRenderGlassTintLadder() throws {
        try XCTSkipIf(outputDirectory == nil, "set AISM_RENDER_DIR to render")
        let states: [SessionSignalState] = [
            .working, .needsInput, .finished, .error, .inactive, .backgroundActive, .uncertain,
        ]
        let tints: [Double] = [0.60, GlassTint.floor, GlassTint.standard, 0.96]
        let ladder = VStack(spacing: 16) {
            ForEach(tints, id: \.self) { tint in
                HStack(spacing: 14) {
                    Text(String(format: "%.2f", tint))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(red: 0.95, green: 0.96, blue: 0.96))
                        .frame(width: 34, alignment: .leading)
                    ForEach(states, id: \.self) { state in
                        SignalButton(
                            style: BeaconStyleFactory.style(for: state, reduceMotion: true),
                            diameter: 10, label: "")
                    }
                }
                .padding(.horizontal, 16)
                .frame(width: 300, height: 44)
                .background(GlassTintLayer(tint: tint))
                .clipShape(RoundedRectangle(cornerRadius: GlassRadius.surface, style: .continuous))
            }
        }
        .padding(24)
        .background(
            LinearGradient(
                colors: [.white, Color(red: 0.55, green: 0.75, blue: 1)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
        try write(ladder, size: NSSize(width: 348, height: 288), name: "glass-tint-ladder")
    }
}

/// In-memory backing for the settings render: no UserDefaults, no disk.
private final class SettingsRenderKeyValueStore: KeyValueStore {
    private var strings: [String: String] = [:]
    private var bools: [String: Bool] = [:]
    func string(forKey key: String) -> String? { strings[key] }
    func setString(_ value: String?, forKey key: String) { strings[key] = value }
    func bool(forKey key: String) -> Bool { bools[key] ?? false }
    func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
}

/// Login start that never touches ServiceManagement.
private final class SettingsRenderLoginItem: LoginItemControlling {
    func currentState() -> LoginStartState { .disabled }
    func setEnabled(_ on: Bool) throws {}
}
