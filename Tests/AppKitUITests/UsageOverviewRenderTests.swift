import AppKit
import SwiftUI
import XCTest
import AccountKit
@testable import AppCore
@testable import AppKitUI
import DomainCore
import InstallerKit
import SessionSourceKit
import UIModel

private final class CannedTransport: AccountHTTPTransport, @unchecked Sendable {
    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        switch url.host {
        case "openrouter.ai":
            return (
                200, Data(#"{"data":{"limit":20,"limit_remaining":7.15,"limit_reset":"monthly","usage":99,"usage_monthly":12.85}}"#.utf8)
            )
        case "api.deepseek.com":
            return (
                200,
                Data(
                    #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}"#
                        .utf8)
            )
        default:
            return (401, Data("{}".utf8))
        }
    }
}

/// Renders the usage overview and the settings sign-in rows with every
/// state that occurs, for review. Skipped unless `AISM_RENDER_DIR` is set;
/// the model assertions run always.
@MainActor
final class UsageOverviewRenderTests: XCTestCase {
    private func populatedModel() async -> AccountsModel {
        let now = Date()
        // Plan F10: AISM saw the sign-in a day earlier, before the snapshot.
        let clock = MutableClock(now.addingTimeInterval(-86_400))
        let snapshot = ClaudeQuotaSnapshot(
            observedAt: now.addingTimeInterval(-90).timeIntervalSince1970,
            windows: [
                .init(
                    minutes: 300, usedPercent: 38,
                    resetsAt: Int(now.addingTimeInterval(7_200).timeIntervalSince1970)),
                .init(
                    minutes: 10_080, usedPercent: 71.5,
                    resetsAt: Int(now.addingTimeInterval(300_000).timeIntervalSince1970)),
            ])
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore([
                    "openrouter": "sk-or", "deepseek": "sk-ds", "kimi": "sk-bad",
                    "mistral": "m-key",
                ]),
                fetcher: AccountBalanceFetcher(transport: CannedTransport()),
                executablePath: { ["claude", "codex", "grok"].contains($0) ? "/bin/\($0)" : nil },
                runStatus: { path, _ in
                    path.hasSuffix("claude")
                        ? (0, #"{"loggedIn":true,"subscriptionType":"max"}"#, "")
                        : (1, "", "Not logged in")
                },
                homeFileExists: { $0 == ".grok/auth.json" },
                claudeSnapshot: { snapshot },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(0) },
                now: { clock.now }))
        await model.performRefresh(force: true)
        clock.now = now
        await model.performRefresh(force: true)
        return model
    }

    func testPopulatedModelCoversEveryVisibleState() async {
        let model = await populatedModel()
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Max"))
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedOut)
        XCTAssertEqual(model.account(id: "grok")?.quota, .notProvided)
        XCTAssertEqual(model.account(id: "kimi")?.quota, .unauthorized)
        XCTAssertEqual(model.account(id: "zai")?.quota, .notConnected)
        if case .current = model.account(id: "openrouter")?.quota {
        } else {
            XCTFail("openrouter should be current")
        }
    }

    /// Every connected provider gets a card (ADR-021 §5, fixed 2026-10-02).
    /// Kimi is signed in with a rejected key: it stays, with a note, because
    /// vanishing would read as signed out. Grok and Mistral have no quota and
    /// say so, below the cards with numbers (order changed 2026-10-08).
    func testOverviewShowsEveryConnectedProvider() async {
        let content = UsageOverviewContent.from(await populatedModel().accounts)
        XCTAssertEqual(content.cards.map(\.id), ["claude", "deepseek", "kimi", "openrouter", "grok", "mistral"])
        let claude = content.cards[0]
        XCTAssertEqual(claude.planText, "Plan: Max")
        XCTAssertEqual(claude.metrics.map(\.label), ["5-Stunden-Limit", "Wochenlimit"])
        XCTAssertEqual(claude.metrics.map(\.value), ["62 % übrig", "28,5 % übrig"])
        XCTAssertNil(claude.note)
        XCTAssertNotNil(content.cards[2].note, "rejected key says so")
        XCTAssertEqual(content.cards[4].metrics, [])
        XCTAssertEqual(
            content.hiddenCount, 9,
            "codex, qwen, kilo, mimo, zai, muse, antigravity, cursor, opencode are not connected")
        XCTAssertNotNil(content.footerText)
    }

    /// The window is as tall as its cards: fewer cards, shorter window.
    func testOverviewHeightFollowsTheCards() async {
        let model = await populatedModel()
        let all = UsageOverviewContent.from(model.accounts)
        let one = UsageOverviewContent(cards: [all.cards[0]], hiddenCount: all.hiddenCount)
        func height(_ content: UsageOverviewContent) -> CGFloat {
            let body = NSHostingView(
                rootView: UsageOverviewBody(
                    content: content, onSignInSettings: {})
            ).fittingSize.height
            return UsageOverviewLayout.size(contentHeight: body, availableHeight: 2_000).height
        }
        XCTAssertLessThan(height(one), height(all))
        XCTAssertLessThan(
            height(one), UsageOverviewLayout.width,
            "one provider must not open a tall window")
        XCTAssertLessThanOrEqual(
            UsageOverviewLayout.size(contentHeight: 5_000, availableHeight: 900).height, 630,
            "never more than 70 % of the screen; the rest scrolls")
    }

    func testRenderUsageOverviewAndSettingsRows() async throws {
        guard let path = ProcessInfo.processInfo.environment["AISM_RENDER_DIR"] else {
            throw XCTSkip("set AISM_RENDER_DIR to render")
        }
        let directory = URL(fileURLWithPath: path)
        let model = await populatedModel()
        let content = UsageOverviewContent.from(model.accounts)
        let bodyHeight = NSHostingView(
            rootView: UsageOverviewBody(
                content: content, onSignInSettings: {})
        ).fittingSize.height
        let size = UsageOverviewLayout.size(contentHeight: bodyHeight, availableHeight: 2_000)
        try render(
            UsageOverviewView(accounts: model, onCollapse: {}, onSignInSettings: {}, onClose: {}),
            size: size,
            to: directory.appendingPathComponent("usage-overview.png"))

        let settingsDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-render-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: settingsDirectory) }
        let settings = SettingsModel(
            settingsURL: settingsDirectory.appendingPathComponent("settings.json"),
            providerHomeURL: settingsDirectory,
            relayInvocation: RelayInvocation(
                executable: settingsDirectory.appendingPathComponent("aism").path),
            settingsStore: SettingsStore(backing: RenderMemoryStore()),
            loginStart: LoginStartModel(control: RenderLoginItem()),
            onHotkeyChanged: { _ in .success })
        try render(
            ProvidersSettingsPage(model: settings, accounts: model)
                .frame(width: 600, height: 900),
            size: NSSize(width: 600, height: 900),
            to: directory.appendingPathComponent("settings-providers-accounts.png"))
    }

    /// The 17-hour fixture from 2026-10-06: Claude windows observed 17 h
    /// ago, the 5-hour window reset since, the weekly one still running.
    private func staleClaudeModel() async -> AccountsModel {
        let now = Date()
        // Plan F10: AISM saw the sign-in a day earlier, before the snapshot.
        let clock = MutableClock(now.addingTimeInterval(-86_400))
        let observed = now.addingTimeInterval(-17 * 3_600)
        let snapshot = ClaudeQuotaSnapshot(
            observedAt: observed.timeIntervalSince1970,
            windows: [
                .init(
                    minutes: 300, usedPercent: 64,
                    resetsAt: Int(observed.addingTimeInterval(7_200).timeIntervalSince1970)),
                .init(
                    minutes: 10_080, usedPercent: 41,
                    resetsAt: Int(now.addingTimeInterval(259_200).timeIntervalSince1970)),
            ])
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: CannedTransport()),
                executablePath: { $0 == "claude" ? "/bin/claude" : nil },
                runStatus: { _, _ in (0, #"{"loggedIn":true,"subscriptionType":"max"}"#, "") },
                homeFileExists: { _ in false },
                claudeSnapshot: { snapshot },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(0) },
                now: { clock.now }))
        await model.performRefresh(force: true)
        clock.now = now
        await model.performRefresh(force: true)
        return model
    }

    /// The stale card keeps both bars: the reset window empty and dimmed
    /// with "Neues Fenster seit …", the weekly one dimmed with its value.
    func testSeventeenHourOldClaudeCardKeepsBothBarsDimmed() async throws {
        let content = UsageOverviewContent.from(await staleClaudeModel().accounts)
        let claude = try XCTUnwrap(content.cards.first { $0.id == "claude" })
        XCTAssertEqual(claude.metrics.map(\.value), ["Unbekannt", "59 % übrig"])
        XCTAssertTrue(claude.metrics[0].detail?.hasPrefix("Neues Fenster seit ") ?? false)
        XCTAssertTrue(claude.metrics.allSatisfy { $0.isStale && $0.remainingFraction != nil })
        XCTAssertNotNil(claude.ageText)
        XCTAssertEqual(
            claude.note,
            UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
    }

    func testRenderStaleOverviewWithFourHeaderButtons() async throws {
        guard let path = ProcessInfo.processInfo.environment["AISM_RENDER_DIR"] else {
            throw XCTSkip("set AISM_RENDER_DIR to render")
        }
        let directory = URL(fileURLWithPath: path)
        let model = await staleClaudeModel()
        let content = UsageOverviewContent.from(model.accounts)
        let bodyHeight = NSHostingView(
            rootView: UsageOverviewBody(
                content: content, onSignInSettings: {})
        ).fittingSize.height
        let size = UsageOverviewLayout.size(contentHeight: bodyHeight, availableHeight: 2_000)
        XCTAssertEqual(size.width, 340)
        try render(
            UsageOverviewView(accounts: model, onCollapse: {}, onSignInSettings: {}, onClose: {}),
            size: size,
            to: directory.appendingPathComponent("usage-overview-17h.png"))
        try render(
            UsageOverviewBody(
                content: content, onSignInSettings: {},
                refreshNotice: UsageOverviewContent.noNewerDataText
            )
            .background(PanelPalette.void)
            .preferredColorScheme(.dark),
            size: NSSize(width: UsageOverviewLayout.width, height: bodyHeight),
            to: directory.appendingPathComponent("usage-overview-17h-no-newer-data.png"))
    }

    private func render<V: View>(_ view: V, size: NSSize, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        window.displayIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}

private final class RenderMemoryStore: KeyValueStore {
    var strings: [String: String] = [:]
    var bools: [String: Bool] = [:]
    func string(forKey key: String) -> String? { strings[key] }
    func setString(_ value: String?, forKey key: String) { strings[key] = value }
    func bool(forKey key: String) -> Bool { bools[key] ?? false }
    func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
}

private final class RenderLoginItem: LoginItemControlling {
    func currentState() -> LoginStartState { .disabled }
    func setEnabled(_ on: Bool) throws {}
}
