import AppKit
import SwiftUI
import XCTest
import AccountKit
import DomainCore
import UIModel
@testable import AppCore
@testable import AppKitUI

/// Every control on the usage overview is recorded, in `ControlCatalog`, and
/// performed with its effect checked: the header buttons change the chrome,
/// refresh the accounts or (gear) open the provider settings, as does the
/// footer link.
@MainActor
final class UsageOverviewControlInventoryTests: XCTestCase {
    private let header: Set<String> = [
        "usage.refresh", "usage.collapse", "usage.settings", "usage.close",
    ]

    /// An accounts model that counts its refresh passes: every pass asks for
    /// the CLI of each provider account, so the count grows per pass. No
    /// Keychain, no network, no login.
    @MainActor
    private final class RefreshSpy {
        private(set) var lookups = 0
        let model: AccountsModel

        init(secrets: InMemorySecretStore) {
            var count = 0
            let counter: (String) -> String? = { _ in
                count += 1; return nil
            }
            model = AccountsModel(
                environment: .init(
                    secrets: secrets,
                    fetcher: AccountBalanceFetcher(),
                    executablePath: counter,
                    runStatus: { _, _ in nil },
                    homeFileExists: { _ in false },
                    claudeSnapshot: { nil },
                    codexWindows: { nil },
                    runLogin: { _, _, _, _ in .exited(0) }))
            read = { count }
        }

        private let read: () -> Int
        var passesObserved: Int { read() }

        func waitUntilLookups(exceed floor: Int) async {
            let deadline = Date().addingTimeInterval(5)
            while read() <= floor, Date() < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }

    private func overview(_ spy: RefreshSpy) -> (
        sheet: ControlInventorySheet,
        calls: () -> [String]
    ) {
        var calls: [String] = []
        let view = UsageOverviewView(
            accounts: spy.model,
            onCollapse: { calls.append("collapse") },
            onSignInSettings: { calls.append("signInSettings") },
            onClose: { calls.append("close") })
        let sheet = inventory(
            view, surface: .usage,
            size: NSSize(width: UsageOverviewLayout.width, height: 600))
        return (sheet, { calls })
    }

    func testOverviewWithoutCardsOffersHeaderAndTheSettingsLink() async {
        let spy = RefreshSpy(secrets: InMemorySecretStore())
        let (sheet, calls) = overview(spy)
        await spy.waitUntilLookups(exceed: 0)
        XCTAssertNotNil(
            UsageOverviewContent.from(spy.model.accounts).emptyText,
            "nothing is signed in, so there is no card")
        sheet.assertExactly(header.union(["usage.signInSettings"]))

        let before = spy.passesObserved
        sheet.perform("usage.refresh")
        await spy.waitUntilLookups(exceed: before)
        XCTAssertGreaterThan(spy.passesObserved, before, "„Aktualisieren“ starts a refresh pass")

        sheet.perform("usage.collapse")
        sheet.perform("usage.settings")
        sheet.perform("usage.close")
        sheet.perform("usage.signInSettings")
        XCTAssertEqual(
            calls(), ["collapse", "signInSettings", "close", "signInSettings"],
            "the gear opens the provider settings")
    }

    func testOverviewWithCardsKeepsTheSameControls() async {
        // A stored key for a provider without a quota source: one card, no
        // network (ADR-021), and the other accounts stay in the footer.
        let spy = RefreshSpy(secrets: InMemorySecretStore(["mistral": "m-key"]))
        let (sheet, calls) = overview(spy)
        await spy.waitUntilLookups(exceed: 0)
        let deadline = Date().addingTimeInterval(5)
        while spy.model.account(id: "mistral")?.signIn != .keyStored, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let content = UsageOverviewContent.from(spy.model.accounts)
        XCTAssertEqual(content.cards.map(\.id), ["mistral"])
        XCTAssertNotNil(content.footerText)

        sheet.assertExactly(header.union(["usage.signInSettings"]))
        sheet.perform("usage.collapse")
        sheet.perform("usage.settings")
        sheet.perform("usage.close")
        sheet.perform("usage.signInSettings")
        XCTAssertEqual(
            calls(), ["collapse", "signInSettings", "close", "signInSettings"],
            "the gear opens the provider settings")
        let before = spy.passesObserved
        sheet.perform("usage.refresh")
        await spy.waitUntilLookups(exceed: before)
        XCTAssertGreaterThan(spy.passesObserved, before)
    }

    /// With every connected provider on a card there is nothing to sign in
    /// to from here, so the footer and its link disappear.
    func testBodyWithoutHiddenProvidersHasNoControls() {
        var calls = 0
        let sheet = inventory(
            UsageOverviewBody(
                content: UsageOverviewContent(cards: [], hiddenCount: 0),
                onSignInSettings: { calls += 1 }),
            surface: .usage, size: NSSize(width: UsageOverviewLayout.width, height: 300))
        sheet.expectNoControls()
        XCTAssertEqual(calls, 0)

        let withFooter = inventory(
            UsageOverviewBody(
                content: UsageOverviewContent(cards: [], hiddenCount: 3),
                onSignInSettings: { calls += 1 }),
            surface: .usage, size: NSSize(width: UsageOverviewLayout.width, height: 300))
        withFooter.assertExactly(["usage.signInSettings"])
        XCTAssertEqual(
            withFooter.records["usage.signInSettings"]?.title,
            UsageOverviewContent.settingsLinkTitle)
        withFooter.perform("usage.signInSettings")
        XCTAssertEqual(calls, 1)
    }

    /// The usage gauge (overview header and rail button) and the gear must
    /// exist as SF Symbols on the supported macOS, or the buttons go blank.
    func testHeaderSymbolsExistOnThisSystem() {
        XCTAssertEqual(UsageOverviewView.symbolName, "gauge.with.dots.needle.33percent")
        for name in [UsageOverviewView.symbolName, "gearshape", "arrow.clockwise"] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    /// Review finding 2026-10-06: the model keeps its last outcome, so a
    /// reopened overview must not replay "Keine neueren Daten"; only an
    /// outcome emitted after the view appeared shows it.
    func testNoNewerDataNoticeOnlyForOutcomesAfterAppearing() {
        typealias Outcome = AccountsModel.ForcedRefreshOutcome
        let stale = Outcome(sequence: 3, foundNewerData: false)
        XCTAssertFalse(
            UsageOverviewView.showsNoNewerDataNotice(stale, sequenceAtAppear: 3),
            "reopen with the retained outcome shows nothing")
        XCTAssertTrue(UsageOverviewView.showsNoNewerDataNotice(stale, sequenceAtAppear: 2))
        XCTAssertFalse(
            UsageOverviewView.showsNoNewerDataNotice(
                Outcome(sequence: 4, foundNewerData: true), sequenceAtAppear: 3))
        XCTAssertFalse(UsageOverviewView.showsNoNewerDataNotice(nil, sequenceAtAppear: 0))
    }

    /// Reopening after a forced refresh: a fresh view over a model that
    /// already holds a "nothing newer" outcome starts with that sequence as
    /// its baseline, so the notice stays hidden.
    func testReopenedOverviewDoesNotReplayTheNotice() async {
        let spy = RefreshSpy(secrets: InMemorySecretStore())
        spy.model.refresh(force: true)
        let deadline = Date().addingTimeInterval(5)
        while spy.model.forcedRefreshOutcome == nil || spy.model.isRefreshing, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let outcome = spy.model.forcedRefreshOutcome
        XCTAssertEqual(outcome?.foundNewerData, false, "nothing signed in, nothing newer")
        XCTAssertTrue(
            UsageOverviewView.showsNoNewerDataNotice(outcome, sequenceAtAppear: 0),
            "the overview that pressed refresh shows it")
        let baseline = UsageOverviewView.sequenceBaseline(spy.model)
        XCTAssertEqual(baseline, outcome?.sequence)
        XCTAssertFalse(
            UsageOverviewView.showsNoNewerDataNotice(
                outcome, sequenceAtAppear: baseline), "the reopened overview does not")
    }

    /// Review finding 2026-10-06: the card ignores its children for
    /// accessibility, so the notice must be in the card's label.
    func testCardAccessibilityLabelIncludesTheRefreshNotice() {
        let card = UsageOverviewPresenter.content(
            accounts: [(UsageAccountCatalog.descriptor(id: "mistral")!, .keyStored, .notProvided)]
        ).cards[0]
        XCTAssertEqual(
            UsageOverviewCardView.accessibilityLabel(card, refreshNotice: nil),
            card.accessibilityLabel)
        XCTAssertEqual(
            UsageOverviewCardView.accessibilityLabel(
                card, refreshNotice: UsageOverviewContent.noNewerDataText),
            card.accessibilityLabel + "; Keine neueren Daten")
        XCTAssertTrue(card.accessibilityLabel.hasPrefix("Mistral"))
    }

    /// Review finding 2026-10-06 (round 2): the notice wiring (`.task`,
    /// `onAppear`) checked on a mounted view. Nothing is signed in, so every
    /// forced refresh finds nothing newer.
    func testMountedOverviewShowsTheNoticeOncePerForcedRefresh() {
        let spy = RefreshSpy(secrets: InMemorySecretStore())
        var events: [Bool] = []
        let size = NSSize(width: UsageOverviewLayout.width, height: 400)
        // The panel builds a new overview each time it switches to it, so a
        // reopen is a new view over the same model.
        func makeHost() -> NSView {
            NSHostingView(
                rootView: UsageOverviewView(
                    accounts: spy.model, onCollapse: {}, onSignInSettings: {}, onClose: {},
                    noticeDuration: 0.2, onNoticeChange: { events.append($0) }
                )
                .frame(width: size.width, height: size.height))
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        func mount() {
            let host = makeHost()
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        func spin(until condition: () -> Bool, timeout: TimeInterval = 5) {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func settleRefresh() { spin { !spy.model.isRefreshing } }

        mount()
        settleRefresh()
        XCTAssertEqual(events, [], "appearing shows no notice")

        spy.model.refresh(force: true)
        spin { events == [true] }
        XCTAssertEqual(events, [true], "an unchanged forced refresh shows the notice")
        spin { events == [true, false] }
        XCTAssertEqual(events, [true, false], "the notice leaves after its duration")

        // Reopen: the model still holds that outcome.
        window.contentView = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        mount()
        settleRefresh()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(events.dropFirst(2).contains(true), "reopening does not replay the notice")

        let before = events.count
        spy.model.refresh(force: true)
        spin { events.dropFirst(before).contains(true) }
        XCTAssertTrue(
            events.dropFirst(before).contains(true),
            "the next unchanged forced refresh shows it again")
    }
}
