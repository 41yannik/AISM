import AppKit
import SwiftUI
import XCTest
import DomainCore
import Persistence
import SessionStoreKit
import ServerKit
import UIModel
@testable import AppCore
@testable import AppKitUI

/// Every control on the compact rail, its toasts and the session board is
/// recorded, listed in `ControlCatalog`, and performed here with its effect
/// checked. Each state is rendered in a real window; the sheet's teardown
/// fails on any rendered control this file forgot.
@MainActor
final class PanelControlInventoryTests: XCTestCase {

    // MARK: Spies

    private final class ActionSpy {
        var calls: [String] = []
        var navigated: [String] = []
        var seen: [String] = []
        var remedies: [NavigationRemedy] = []

        var actions: PanelActions {
            PanelActions(
                openSettings: { self.calls.append("openSettings") },
                openProviderSettings: { self.calls.append("openProviderSettings") },
                navigate: { self.navigated.append($0) },
                markSeen: { self.seen.append($0) },
                performNavigationRemedy: { self.remedies.append($0) },
                openAccessibilitySettings: { self.calls.append("openAccessibilitySettings") },
                returnToOrigin: { self.calls.append("returnToOrigin") })
        }
    }

    /// A chrome model whose mode changes are observable without a panel.
    private func spiedChrome() -> (
        PanelChromeModel, modes: () -> [PanelPresentationMode],
        hides: () -> Int
    ) {
        let chrome = PanelChromeModel()
        var modes: [PanelPresentationMode] = []
        var hides = 0
        chrome.onSetMode = { mode in
            modes.append(mode)
            chrome.setPresentationMode(mode)
        }
        chrome.onHide = { hides += 1 }
        return (chrome, { modes }, { hides })
    }

    // MARK: Fixtures

    private final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        init(initial: MonitorState?) { stored = initial }
        func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        func save(_ state: MonitorState) throws { lock.lock(); defer { lock.unlock() }; stored = state }
    }

    private let base = Date(timeIntervalSince1970: 1_000)
    private let unseenKey = SessionKey(provider: "claude-code", providerSessionID: "unseen")
    private let seenKey = SessionKey(provider: "codex", providerSessionID: "seen")

    private func event(_ key: SessionKey, _ kind: EventKind, at offset: TimeInterval) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: base.addingTimeInterval(offset), receivedAt: base.addingTimeInterval(offset),
            observation: SessionObservation(key: key, cwd: "/tmp/proj-\(key.providerSessionID)"),
            kind: kind)
    }

    private func diagnostics() -> DiagnosticsInputs {
        DiagnosticsInputs(
            socketPath: "/tmp/s.sock", listening: { true },
            serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
            hooksInstalled: { true }, hotkeyStatus: { .registered })
    }

    /// An app model fed through the ordered ingestion path with two live
    /// sessions (one waiting for input, hence acknowledgeable) or none.
    private func appModel(sessions: Bool) async -> AppModel {
        let store = SessionStore(persistence: MemoryStore(initial: nil), now: { self.base })
        let model = AppModel(store: store, diagnostics: diagnostics(), now: { self.base })
        await model.start()
        addTeardownBlock { @MainActor in model.stop() }
        guard sessions else { return model }
        await store.apply(event(seenKey, .userPromptSubmit, at: 0))
        await store.apply(event(unseenKey, .userPromptSubmit, at: 1))
        await store.apply(event(unseenKey, .notification(.agentNeedsInput), at: 2))
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline,
            !(model.rows.count == 2 && model.rows.contains { $0.canAcknowledge })
        {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return model
    }

    private func boardSnapshot() -> SessionBoardSnapshot {
        SessionBoardSnapshot(
            rows: [
                SessionBoardRow(
                    id: "a", signalState: .needsInput, statusLabel: "wartet",
                    sessionTitle: "proj-a", sessionSubtitle: "Claude Code",
                    windowLabel: "Terminal", durationText: "1 min",
                    canNavigate: true, canAcknowledge: true),
                SessionBoardRow(
                    id: "b", signalState: .working, statusLabel: "arbeitet",
                    sessionTitle: "proj-b", sessionSubtitle: "Codex",
                    windowLabel: "—", durationText: "2 min",
                    canNavigate: false, canAcknowledge: false,
                    isSubagentDerived: true),
            ],
            legend: SessionBoardProjection.emptyLegend(), sessionCount: 2)
    }

    private let header: Set<String> = ["panel.usage", "panel.expand", "panel.settings", "panel.close"]
    private let boardHeader: Set<String> = ["board.collapse", "board.settings", "board.close"]

    private func performHeader(
        _ sheet: ControlInventorySheet, spy: ActionSpy,
        modes: () -> [PanelPresentationMode], hides: () -> Int
    ) {
        sheet.perform("panel.usage")
        XCTAssertEqual(modes(), [.usage], "the usage gauge opens the usage overview")
        sheet.perform("panel.expand")
        XCTAssertEqual(modes(), [.usage, .board], "expand opens the board")
        sheet.perform("panel.settings")
        XCTAssertEqual(spy.calls, ["openSettings"])
        sheet.perform("panel.close")
        XCTAssertEqual(hides(), 1)
    }

    // MARK: Compact rail

    func testCompactRailWithSessionsOffersHeaderSignalsAndAcknowledge() async {
        let model = await appModel(sessions: true)
        XCTAssertEqual(model.rows.count, 2)
        let spy = ActionSpy()
        let (chrome, modes, hides) = spiedChrome()
        let sheet = inventory(
            PanelContentView(
                model: model, chrome: chrome, actions: spy.actions,
                onHoverChanged: { _, _, _ in }),
            surface: .panel,
            size: HorizontalPanelLayout.size(sessionCount: 2, maximumWidth: 2_000))

        var expected = header
        for row in model.rows {
            expected.insert("panel.session.\(row.id)")
            expected.insert("panel.markSeen.\(row.id)")
        }
        sheet.assertExactly(expected)
        performHeader(sheet, spy: spy, modes: modes, hides: hides)

        for row in model.rows {
            XCTAssertTrue(row.canNavigate, "\(row.id) is an ordinary session")
            sheet.perform("panel.session.\(row.id)")
            XCTAssertEqual(spy.navigated.last, row.id, "the dot jumps to the session's window")
            if row.canAcknowledge {
                sheet.perform("panel.markSeen.\(row.id)")
                XCTAssertEqual(spy.seen.last, row.id, "option-click acknowledges")
            } else {
                sheet.assertDisabled("panel.markSeen.\(row.id)")
            }
        }
        XCTAssertEqual(spy.navigated.count, 2)
        XCTAssertEqual(
            spy.seen, [unseenKey.storageKey],
            "only the unseen session can be acknowledged")
    }

    func testCompactRailWithoutSessionsOffersOnlyTheHeader() async {
        let model = await appModel(sessions: false)
        XCTAssertEqual(model.emptyState, .noSessions)
        let spy = ActionSpy()
        let (chrome, modes, hides) = spiedChrome()
        let sheet = inventory(
            PanelContentView(
                model: model, chrome: chrome, actions: spy.actions,
                onHoverChanged: { _, _, _ in }),
            surface: .panel, size: HorizontalPanelLayout.emptyStateSize(for: .noSessions))
        sheet.assertExactly(header)
        performHeader(sheet, spy: spy, modes: modes, hides: hides)
    }

    func testEveryEmptyStateOffersAtMostTheSettings() {
        for kind in EmptyStateKind.all {
            let spy = ActionSpy()
            let sheet = inventory(
                PanelEmptyStateView(kind: kind, actions: spy.actions),
                surface: .panel, size: HorizontalPanelLayout.emptyStateSize(for: kind))
            if kind.actionTitle != nil {
                sheet.assertExactly(["panel.emptyState.openSettings"])
                XCTAssertEqual(sheet.records["panel.emptyState.openSettings"]?.title, kind.actionTitle)
                sheet.perform("panel.emptyState.openSettings")
                XCTAssertEqual(spy.calls, ["openSettings"], "\(kind)")
            } else {
                sheet.expectNoControls()
            }
        }
    }

    // MARK: Toasts and banner

    func testFeedbackToastOffersItsRemediesAndNothingWhenInformational() {
        let spy = ActionSpy()
        let feedback = NavigationFeedback(
            message: "Kein passendes Fenster gefunden", cause: .unbound,
            primary: .openInNewWindow(storageKey: "k"), secondary: .acknowledge(storageKey: "k"))
        let toastSize = NSSize(
            width: HorizontalPanelLayout.toastMinimumWidth,
            height: HorizontalPanelLayout.toastHeight)
        let sheet = inventory(
            NavigationFeedbackToastView(feedback: feedback, actions: spy.actions),
            surface: .panel, size: toastSize)
        sheet.assertExactly(["panel.toast.primary", "panel.toast.secondary"])
        XCTAssertEqual(sheet.records["panel.toast.primary"]?.title, "In neuem Fenster öffnen")
        XCTAssertEqual(sheet.records["panel.toast.secondary"]?.title, "Als gesehen markieren")
        sheet.perform("panel.toast.primary")
        sheet.perform("panel.toast.secondary")
        XCTAssertEqual(spy.remedies, [.openInNewWindow(storageKey: "k"), .acknowledge(storageKey: "k")])

        let primaryOnly = inventory(
            NavigationFeedbackToastView(
                feedback: NavigationFeedback(
                    message: "Sprung abgebrochen", cause: .raiseFailed,
                    primary: .retry(storageKey: "k")),
                actions: spy.actions),
            surface: .panel, size: toastSize)
        primaryOnly.assertExactly(["panel.toast.primary"])
        primaryOnly.perform("panel.toast.primary")
        XCTAssertEqual(spy.remedies.last, .retry(storageKey: "k"))

        let informational = inventory(
            NavigationFeedbackToastView(
                feedback: NavigationFeedback(message: "App geöffnet", cause: .noFailure),
                actions: spy.actions),
            surface: .panel, size: toastSize)
        informational.expectNoControls()
    }

    func testReturnToastGoesBackToTheOrigin() {
        let spy = ActionSpy()
        let sheet = inventory(
            ReturnToastView(origin: "Visual Studio Code", actions: spy.actions),
            surface: .panel,
            size: NSSize(
                width: HorizontalPanelLayout.toastMinimumWidth,
                height: HorizontalPanelLayout.toastHeight))
        sheet.assertExactly(["panel.toast.return"])
        XCTAssertEqual(sheet.records["panel.toast.return"]?.title, "Zurück zu Visual Studio Code")
        sheet.perform("panel.toast.return")
        XCTAssertEqual(spy.calls, ["returnToOrigin"])
    }

    func testHealthBannerOffersTheSettingsOnlyForHookCauses() throws {
        let size = NSSize(
            width: HorizontalPanelLayout.toastMinimumWidth,
            height: HorizontalPanelLayout.toastHeight)
        let spy = ActionSpy()
        let hooks = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hooksDisabledGlobally, scope: .globalTrackingLoss))
        let sheet = inventory(
            HealthBannerView(presentation: hooks, actions: spy.actions),
            surface: .panel, size: size)
        sheet.assertExactly(["panel.health.openSettings"])
        sheet.perform("panel.health.openSettings")
        XCTAssertEqual(spy.calls, ["openSettings"])

        let degraded = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hostDegraded, scope: .globalTrackingLoss))
        inventory(
            HealthBannerView(presentation: degraded, actions: spy.actions),
            surface: .panel, size: size
        ).expectNoControls()
    }

    // MARK: Session board

    func testBoardRowsOfferTapOpenAndAcknowledgeWhereAllowed() {
        let spy = ActionSpy()
        var collapses = 0
        var closes = 0
        let sheet = inventory(
            SessionBoardView(
                snapshot: boardSnapshot(), emptyState: nil, animates: false,
                actions: spy.actions,
                onCollapse: { collapses += 1 }, onClose: { closes += 1 }),
            surface: .board, size: SessionBoardLayout.size)
        sheet.assertExactly(
            boardHeader.union([
                "board.row.a", "board.open.a", "board.markSeen.a",
                "board.row.b", "board.open.b",
            ]))

        sheet.perform("board.collapse")
        XCTAssertEqual(collapses, 1)
        sheet.perform("board.close")
        XCTAssertEqual(closes, 1)
        sheet.perform("board.settings")
        XCTAssertEqual(spy.calls, ["openSettings"])

        sheet.perform("board.row.a")
        sheet.perform("board.open.a")
        XCTAssertEqual(spy.navigated, ["a", "a"], "row click and „Öffnen“ both navigate")
        sheet.perform("board.markSeen.a")
        XCTAssertEqual(spy.seen, ["a"])

        // A structurally unbindable row keeps its controls visible but inert.
        sheet.assertDisabled("board.row.b")
        sheet.assertDisabled("board.open.b")
        XCTAssertEqual(sheet.records["board.open.b"]?.title, "Nebenagent-Status ohne direktes Fenster")
    }

    func testEmptyBoardOffersHeaderAndAtMostTheSettings() {
        for kind in EmptyStateKind.all {
            let spy = ActionSpy()
            var collapses = 0
            var closes = 0
            let sheet = inventory(
                SessionBoardView(
                    snapshot: .empty, emptyState: kind, animates: false,
                    actions: spy.actions,
                    onCollapse: { collapses += 1 }, onClose: { closes += 1 }),
                surface: .board, size: SessionBoardLayout.size)
            let action: Set<String> = kind.actionTitle == nil ? [] : ["board.emptyState.openSettings"]
            sheet.assertExactly(boardHeader.union(action))
            sheet.perform("board.collapse")
            sheet.perform("board.close")
            sheet.perform("board.settings")
            XCTAssertEqual(collapses, 1, "\(kind)")
            XCTAssertEqual(closes, 1, "\(kind)")
            if kind.actionTitle != nil {
                sheet.perform("board.emptyState.openSettings")
                XCTAssertEqual(spy.calls, ["openSettings", "openSettings"], "\(kind)")
            } else {
                XCTAssertEqual(spy.calls, ["openSettings"], "\(kind)")
            }
        }
    }

    // MARK: The checklist itself

    /// A rendered control nobody exercised is reported by name, as is one
    /// the catalog does not know; a complete sheet reports nothing.
    func testSheetReportsUnexercisedAndUncataloguedControls() {
        let records: [String: ControlRecord] = [
            "panel.close": ControlRecord(id: "panel.close", title: "Panel schließen", kind: .action) {},
            "panel.settings": ControlRecord(
                id: "panel.settings", title: "Einstellungen öffnen",
                kind: .action
            ) {},
            "panel.rogue": ControlRecord(id: "panel.rogue", title: "Rogue", kind: .action) {},
            "panel.toast.return": ControlRecord(
                id: "panel.toast.return", title: "Zurück",
                kind: .presents("Dialog")
            ) {},
        ]
        let sheet = ControlInventorySheet(surface: .panel, records: records)
        sheet.perform("panel.settings")
        XCTAssertEqual(
            sheet.problems(),
            [
                "no assertExactly or expectNoControls on this sheet",
                "panel.close was rendered but never exercised",
                "panel.rogue is not in ControlCatalog.panel",
                "panel.toast.return is recorded as presents but catalogued as action",
                "panel.toast.return was rendered but never exercised",
            ])
        sheet.assertExactly(Set(records.keys))
        XCTAssertEqual(
            sheet.problems(),
            [
                "panel.close was rendered but never exercised",
                "panel.rogue is not in ControlCatalog.panel",
                "panel.toast.return is recorded as presents but catalogued as action",
                "panel.toast.return was rendered but never exercised",
            ])

        let complete = ControlInventorySheet(
            surface: .panel,
            records: [
                "panel.close": records["panel.close"]!
            ])
        complete.perform("panel.close")
        XCTAssertEqual(
            complete.problems(), ["no assertExactly or expectNoControls on this sheet"],
            "performing everything is not an expectation about the set")
        complete.assertExactly(["panel.close"])
        XCTAssertEqual(complete.problems(), [])
        complete.verify()

        // An empty surface passes only once the test says it expects nothing.
        let empty = ControlInventorySheet(surface: .usage, records: [:])
        XCTAssertEqual(empty.problems(), ["no assertExactly or expectNoControls on this sheet"])
        empty.expectNoControls()
        XCTAssertEqual(empty.problems(), [])
    }
}
