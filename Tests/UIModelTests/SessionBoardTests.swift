import XCTest
@testable import UIModel
import DomainCore

final class SessionBoardTests: XCTestCase {

    private func row(
        id: String,
        state: SessionSignalState,
        name: String = "AISM",
        provider: String = "Claude",
        activity: String = "arbeitet",
        duration: String = "1m",
        detail: SessionDetail = SessionDetail(lines: [])
    ) -> SessionRowModel {
        SessionRowModel(
            id: id, signalState: state, name: name, providerName: provider,
            activityLabel: activity, durationText: duration,
            confidenceText: "exakt", accessibilityLabel: name,
            canAcknowledge: false, confidence: .exact, detail: detail)
    }

    func testBoardLayoutIsFixed() {
        XCTAssertEqual(SessionBoardLayout.width, 760)
        XCTAssertEqual(SessionBoardLayout.height, 440)
        XCTAssertEqual(SessionBoardLayout.size, CGSize(width: 760, height: 440))
    }

    /// The header row and the data rows are laid out separately from the same
    /// constants. If the fixed columns ever outgrow the table, SESSION would be
    /// squeezed to nothing and the two would visibly disagree.
    func testFixedColumnsLeaveTheSessionColumnRealRoom() {
        let fixed =
            SessionBoardLayout.statusColumnWidth
            + SessionBoardLayout.windowColumnWidth
            + SessionBoardLayout.timeColumnWidth
            + SessionBoardLayout.actionColumnWidth
        let table =
            SessionBoardLayout.width - SessionBoardLayout.sidebarWidth - 1
            - 2 * SessionBoardLayout.rowHorizontalPadding
        XCTAssertLessThan(fixed, table, "the fixed columns fill the whole table")
        XCTAssertEqual(SessionBoardLayout.sessionColumnWidth, table - fixed, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(
            SessionBoardLayout.sessionColumnWidth, 180,
            "a project name over its provider subtitle needs the room")
        XCTAssertEqual(
            SessionBoardLayout.sidebarWidth, 190,
            "the legend must fit Hintergrundarbeit and its count")
        XCTAssertEqual(
            SessionBoardLayout.statusColumnWidth, 118,
            "the table status must fit Hintergrundarbeit beside its signal")
    }

    /// The board exists to show more than the rail can, so it stays larger than
    /// the rail in both dimensions however much either shrinks.
    func testBoardStaysLargerThanTheRail() {
        let rail = HorizontalPanelLayout.size(sessionCount: 8, maximumWidth: 4_000)
        XCTAssertGreaterThan(SessionBoardLayout.width, rail.width)
        XCTAssertGreaterThan(SessionBoardLayout.height, rail.height)
    }

    /// With usage removed from the board, header chrome leaves room for a
    /// useful session overview before scrolling.
    func testTheTableKeepsRoomForSeveralRows() {
        let chrome =
            SessionBoardLayout.headerHeight
            + SessionBoardLayout.columnHeaderHeight
        let rows = (SessionBoardLayout.height - chrome) / SessionBoardLayout.rowHeight
        XCTAssertGreaterThanOrEqual(rows, 8, "only \(rows) rows fit before scrolling")
    }

    func testBoardRowsMapStatusAndWindow() {
        let detail = SessionDetail(lines: [
            ("Status", "arbeitet"),
            ("Terminal", "ttys002"),
        ])
        var model = row(id: "1", state: .working, detail: detail)
        // Prefer projected windowLabel over detail.
        model = SessionRowModel(
            id: "1", signalState: .working, name: "AISM", providerName: "Claude",
            activityLabel: "arbeitet", durationText: "1m", confidenceText: "exakt",
            accessibilityLabel: "AISM", canAcknowledge: false, confidence: .exact,
            detail: detail, windowLabel: "VS Code")
        let rows = SessionBoardProjection.boardRows(from: [model])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].statusLabel, "arbeitet")
        XCTAssertEqual(rows[0].sessionTitle, "AISM")
        XCTAssertEqual(rows[0].sessionSubtitle, "Claude · arbeitet")
        XCTAssertEqual(rows[0].windowLabel, "VS Code")
        XCTAssertEqual(rows[0].durationText, "1m")
    }

    func testBoardMarksChildDerivedStatusAndDisablesNavigation() {
        let model = SessionRowModel(
            id: "root", signalState: .error, name: "AISM", providerName: "Claude",
            activityLabel: "Fehler", durationText: "1m", confidenceText: "exakt",
            accessibilityLabel: "AISM", canAcknowledge: false, confidence: .exact,
            canNavigate: false, isSubagentDerived: true)

        let row = SessionBoardProjection.boardRows(from: [model])[0]

        XCTAssertEqual(row.sessionSubtitle, "Claude · Fehler · Nebenagent")
        XCTAssertFalse(row.canNavigate)
        XCTAssertTrue(row.isSubagentDerived)
    }

    /// The 118 pt status column keeps its one word; the subtitle and the
    /// spoken status carry "Hintergrundstatus unklar" so neither claims a
    /// plain whole-session finish.
    func testUnverifiedBackgroundCompletionIsSpokenAndShownInTheSubtitle() {
        var model = SessionRowModel(
            id: "bg", signalState: .finished, name: "AISM", providerName: "Claude",
            activityLabel: "fertig · Hintergrundstatus unklar", durationText: "3m",
            confidenceText: "exakt", accessibilityLabel: "AISM", canAcknowledge: false,
            confidence: .exact)
        model.backgroundCompletionUnverified = true

        let row = SessionBoardProjection.boardRows(from: [model])[0]

        XCTAssertEqual(row.statusLabel, "fertig")
        XCTAssertEqual(row.spokenStatusLabel, "fertig, Hintergrundstatus unklar")
        XCTAssertEqual(row.sessionSubtitle, "Claude · fertig · Hintergrundstatus unklar")
    }

    func testSpokenStatusEqualsTheVisibleStatusWithoutTheQualifier() {
        let model = row(id: "w", state: .working)
        let board = SessionBoardProjection.boardRows(from: [model])[0]
        XCTAssertEqual(board.spokenStatusLabel, board.statusLabel)
    }

    /// Built the way `PanelViewModel.sessionRows` builds it, so the assertion
    /// covers what the board is actually handed. The old version constructed
    /// the raw "—" sentinel, which the projection has not produced since the
    /// window wording moved into `presentWindowLabel`.
    func testBoardRowsMapMissingWindowToKeinFenster() {
        let model = SessionRowModel(
            id: "1", signalState: .uncertain, name: "AISM", providerName: "Claude",
            activityLabel: "unklar", durationText: "1m", confidenceText: "unklar",
            accessibilityLabel: "AISM", canAcknowledge: false, confidence: .unknown,
            detail: SessionDetail(lines: []),
            windowLabel: PanelViewModel.presentWindowLabel(nil))
        let rows = SessionBoardProjection.boardRows(from: [model])
        XCTAssertEqual(rows[0].windowLabel, "kein Fenster")
        XCTAssertEqual(rows[0].statusLabel, "unklar")
    }

    /// A session with no host program but a TTY still names its window. The
    /// board used to re-derive this from the hover card; `HostWindowLabel.make`
    /// has covered it all along, which is why that fallback could go.
    func testBoardRowsShowATerminalSessionsWindow() {
        let label = HostWindowLabel.make(hostProgram: nil, tty: "/dev/ttys002", processTree: [])
        let model = SessionRowModel(
            id: "1", signalState: .working, name: "AISM", providerName: "Claude",
            activityLabel: "arbeitet", durationText: "1m", confidenceText: "exakt",
            accessibilityLabel: "AISM", canAcknowledge: false, confidence: .exact,
            detail: SessionDetail(lines: [("Terminal", "ttys002")]),
            windowLabel: PanelViewModel.presentWindowLabel(label))
        let rows = SessionBoardProjection.boardRows(from: [model])
        XCTAssertEqual(rows[0].windowLabel, "Terminal · ttys002")
    }

    func testLegendTotalMatchesSessionCount() {
        let rows = [
            row(id: "1", state: .uncertain),
            row(id: "2", state: .uncertain),
            row(id: "3", state: .finished, activity: "fertig"),
        ]
        let legend = SessionBoardProjection.legend(from: rows)
        XCTAssertEqual(SessionBoardProjection.legendTotal(legend), 3)
        XCTAssertEqual(SessionBoardProjection.snapshot(rows: rows).sessionCount, 3)
    }

    func testHostPathClassification() {
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Visual Studio Code.app/Contents/MacOS/Code"),
            "VS Code")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Cursor.app/Contents/MacOS/Cursor"),
            "Cursor")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Antigravity.app/Contents/MacOS/Antigravity"),
            "Antigravity")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Windsurf.app/Contents/MacOS/Windsurf"),
            "Windsurf")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Zed.app/Contents/MacOS/zed"),
            "Zed")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
            "iTerm2")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Ghostty.app/Contents/MacOS/ghostty"),
            "Ghostty")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath(
                "/Applications/Warp.app/Contents/MacOS/stable"),
            "Warp")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "antigravity"), "Antigravity")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "windsurf"), "Windsurf")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "zed"), "Zed")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "iterm"), "iTerm2")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "iterm2"), "iTerm2")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "ghostty"), "Ghostty")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "warp"), "Warp")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "cmux"), "cmux")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "jetbrains"), "JetBrains")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "claude-desktop"), "Claude Desktop")
        XCTAssertEqual(HostWindowLabel.displayName(forProgram: "codex-app"), "Codex")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath("/Applications/cmux.app/Contents/MacOS/cmux"),
            "cmux")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath("/Applications/IntelliJ IDEA.app/Contents/MacOS/idea"),
            "JetBrains")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath("/Applications/Claude.app/Contents/MacOS/Claude"),
            "Claude Desktop")
        XCTAssertEqual(
            HostWindowLabel.classifyExecutablePath("/Applications/Codex.app/Contents/MacOS/Codex"),
            "Codex")
        XCTAssertEqual(
            HostWindowLabel.displayName(forProgram: "vsCodeFamily"),
            "VS Code")
        XCTAssertEqual(
            HostWindowLabel.make(hostProgram: "vsCodeFamily", tty: nil, processTree: []),
            "VS Code")
        XCTAssertEqual(
            HostWindowLabel.make(hostProgram: nil, tty: "/dev/ttys002", processTree: []),
            "Terminal · ttys002")
    }

    func testLegendCountsPerState() {
        let legend = SessionBoardProjection.legend(from: [
            row(id: "1", state: .working),
            row(id: "2", state: .working),
            row(id: "3", state: .needsInput, activity: "wartet"),
            row(id: "4", state: .finished, activity: "fertig"),
            row(id: "5", state: .inactive, activity: "inaktiv"),
        ])
        let byState = Dictionary(uniqueKeysWithValues: legend.map { ($0.state, $0.count) })
        XCTAssertEqual(byState[.working], 2)
        XCTAssertEqual(byState[.needsInput], 1)
        XCTAssertEqual(byState[.finished], 1)
        XCTAssertEqual(byState[.inactive], 1)
        XCTAssertNil(byState[.idle])
        XCTAssertEqual(byState[.error], 0)
        XCTAssertEqual(legend.count, SessionBoardLabels.legendOrder.count)
    }

    /// The board tints legend and ratio bar by bucket, so an inactive row must
    /// not arrive there wearing the grey that means "no usable evidence".
    func testInactiveRowsGetTheirOwnLegendLineAndBucket() throws {
        let legend = SessionBoardProjection.legend(from: [
            row(id: "1", state: .inactive, activity: "inaktiv"),
            row(id: "2", state: .uncertain),
        ])
        let inactive = try XCTUnwrap(legend.first { $0.state == .inactive })
        let uncertain = try XCTUnwrap(legend.first { $0.state == .uncertain })
        XCTAssertEqual(inactive.label, "inaktiv")
        XCTAssertEqual(inactive.bucket, .inactive)
        XCTAssertNotEqual(inactive.bucket, uncertain.bucket)
        XCTAssertTrue(SessionBoardLabels.legendOrder.contains(.inactive))
    }

    func testGermanStatusLabels() {
        XCTAssertEqual(SessionBoardLabels.status(.working), "arbeitet")
        XCTAssertEqual(SessionBoardLabels.status(.needsInput), "wartet")
        XCTAssertEqual(SessionBoardLabels.status(.finished), "fertig")
        XCTAssertEqual(SessionBoardLabels.status(.error), "Fehler")
        XCTAssertEqual(SessionBoardLabels.status(.idle), "bereit")
        XCTAssertEqual(SessionBoardLabels.status(.uncertain), "unklar")
        XCTAssertEqual(SessionBoardLabels.status(.inactive), "inaktiv")
        XCTAssertEqual(SessionBoardLabels.status(.backgroundActive), "Hintergrundarbeit")
    }

    func testSnapshotContainsOnlyBoardStatusData() {
        let snap = SessionBoardProjection.snapshot(
            rows: [row(id: "1", state: .working)])
        XCTAssertEqual(snap.sessionCount, 1)
        XCTAssertFalse(Mirror(reflecting: snap).children.contains { $0.label == "usage" })
    }

    // MARK: Usage formatting

    func testCompactTokenNotation() {
        XCTAssertEqual(UsageValueFormatter.compact(0), "0")
        XCTAssertEqual(UsageValueFormatter.compact(999), "999")
        XCTAssertEqual(UsageValueFormatter.compact(1_000), "1.0k")
        XCTAssertEqual(UsageValueFormatter.compact(12_345), "12.3k")
        XCTAssertEqual(UsageValueFormatter.compact(340_000), "340k")
        XCTAssertEqual(UsageValueFormatter.compact(1_234_567), "1.2M")
        XCTAssertEqual(UsageValueFormatter.compact(123_456_789), "123M")
    }

    func testTokensTextSumsModelsAndShowsCacheOnlyWhenPresent() {
        let plain = UsageValueFormatter.tokensText([
            "claude-sonnet-5": UsageTokenTotals(inputTokens: 1_200_000, outputTokens: 340_000)
        ])
        XCTAssertEqual(plain, "1.2M in · 340k out")

        let withCache = UsageValueFormatter.tokensText([
            "claude-sonnet-5": UsageTokenTotals(
                inputTokens: 10_000, outputTokens: 5_000,
                cacheReadTokens: 2_000, cacheWriteTokens: 1_000),
            "claude-haiku-4-5-20251001": UsageTokenTotals(inputTokens: 47_000),
        ])
        XCTAssertEqual(withCache, "57.0k in · 5.0k out", "cache tokens stay out of the card")
    }

    func testWindowFormattingShowsRemainingPercentAndReportedReset() throws {
        let gmt = TimeZone(secondsFromGMT: 0)!
        // 1_787_301_745 = 2026-08-21 08:42:25 UTC.
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 83.0, windowMinutes: 10_080,
                resetsAtEpochSeconds: 1_787_301_745))
        XCTAssertEqual(UsageValueFormatter.remainingText(window), "17 % übrig")
        XCTAssertEqual(
            UsageValueFormatter.resetText(window.resetsAt, timeZone: gmt),
            "Zurücksetzung am\u{00A0}21.08. um\u{00A0}08:42\u{00A0}Uhr")
        XCTAssertEqual(
            UsageValueFormatter.windowLabel(minutes: window.windowMinutes),
            "7 Tage")
    }

    func testRemainingTextKeepsOneExactDecimalAndAbsentReset() {
        let window = UsageWindow(validatedPercent: 40.6, windowMinutes: 300)
        XCTAssertEqual(UsageValueFormatter.remainingText(window!), "59,4 % übrig")
        XCTAssertNil(UsageValueFormatter.resetText(window!.resetsAt))
        XCTAssertEqual(UsageValueFormatter.windowLabel(minutes: 300), "5 Std.")
    }

    func testUsageScopeLabels() {
        XCTAssertEqual(
            UsageScopeLabels.scopeText(.sinceObservationStart),
            "seit Beobachtungsstart")
        XCTAssertEqual(
            UsageScopeLabels.scopeText(.providerSessionTotal),
            "Session-Gesamt")
        XCTAssertEqual(
            UsageScopeLabels.scopeText(.providerAccountSnapshot),
            "Anbieter-Kontingent")
    }
}
