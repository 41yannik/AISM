import AppKit
import SwiftUI
import XCTest
import AccountKit
@testable import AppCore
@testable import AppKitUI
import DomainCore
import UIModel

/// Every state a surface can show, rendered as the real view in a real window
/// on every run. The `AISM_RENDER_DIR` harness photographs a few of these for
/// a human and is skipped everywhere else; this matrix is not skipped, so a
/// state that traps, outgrows its box or loses its spoken label fails the
/// normal suite.
///
/// Per state it checks three things: rendering does not trap, the rendered
/// size stays inside the surface's existing layout constants, and the label
/// the view speaks for that state is not empty.
///
/// The spoken label is read where the view takes it from (the presenter
/// value bound to `.accessibilityLabel` or the `Text` it combines), not from
/// the accessibility tree: SwiftUI builds that tree only for an assistive
/// client, and inside XCTest an `NSHostingView` reports no children at all
/// (checked 2026-10-03). The controls each state shows are read from the
/// `ControlRecorder` of the rendered view, so a state that renders the wrong
/// row still fails here.
///
/// The enums with associated values are enumerated through exhaustive
/// switches (`caseName`), so a new case fails to compile here until the
/// matrix renders it.
@MainActor
final class ViewStateMatrixTests: XCTestCase {

    // MARK: Harness

    private var windows: [NSWindow] = []
    private var releases: [() -> Void] = []

    override func tearDown() {
        releases.forEach { $0() }
        releases = []
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    /// Hosts `view` in a real window at `size` with a control recorder, lays
    /// it out, lets the first tasks run and returns the controls it rendered.
    @discardableResult
    private func host<V: View>(_ view: V, size: NSSize, settle: TimeInterval = 0.15)
        -> (view: NSView, controls: [String: ControlRecord])
    {
        let recorder = ControlRecorder()
        let host = NSHostingView(rootView: view.environment(\.controlRecorder, recorder))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.titled],
            backing: .buffered, defer: false)
        // The test owns the window; AppKit must not release it again on close.
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return (host, recorder.records)
    }

    /// The size a view asks for at a fixed width, height left free.
    private func fittingSize<V: View>(_ view: V, width: CGFloat) -> CGSize {
        host(view.frame(width: width), size: NSSize(width: width, height: 2_000)).view.fittingSize
    }

    /// The label a state speaks must say something.
    private func assertLabel(
        _ label: String, _ name: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(
            label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "\(name): empty accessibility label", file: file, line: line)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for sub in view.subviews { found += scrollViews(in: sub) }
        return found
    }

    /// The text before the first format specifier of a localized format.
    private func stem(_ format: String) -> String {
        String(format.prefix { $0 != "%" }).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Empty states

    /// Exhaustive on purpose: a new case does not compile until it is named
    /// here, and the assertion below then fails until `EmptyStateKind.all`
    /// carries it, so the matrix cannot silently miss a state.
    private func caseName(_ kind: EmptyStateKind) -> String {
        switch kind {
        case .noSessions: return "noSessions"
        case .stateRecovered: return "stateRecovered"
        case .hooksMissing: return "hooksMissing"
        case .hooksDisabledGlobally: return "hooksDisabledGlobally"
        case .integrationPointsElsewhere: return "integrationPointsElsewhere"
        case .integrationBrokenTarget: return "integrationBrokenTarget"
        case .hostDegraded: return "hostDegraded"
        }
    }

    func testEveryEmptyStateRendersInsideItsBoxAndSpeaksItsTitle() {
        XCTAssertEqual(
            Set(EmptyStateKind.all.map(caseName)),
            [
                "noSessions", "stateRecovered", "hooksMissing", "hooksDisabledGlobally",
                "integrationPointsElsewhere", "integrationBrokenTarget", "hostDegraded",
            ], "EmptyStateKind.all must list every case")
        for kind in EmptyStateKind.all {
            let box = HorizontalPanelLayout.emptyStateSize(for: kind)
            let budget =
                box.height - HorizontalPanelLayout.headerHeight
                - HorizontalPanelLayout.bottomPadding
            let view = PanelEmptyStateView(kind: kind, actions: .inert)
            let size = fittingSize(view, width: box.width)
            XCTAssertLessThanOrEqual(size.width, box.width, "\(kind) is wider than its box")
            XCTAssertLessThanOrEqual(
                size.height, budget,
                "\(kind) needs \(size.height) pt, box gives \(budget)")
            let controls = host(view, size: NSSize(width: box.width, height: budget)).controls
            assertLabel(kind.title, "\(kind)")
            XCTAssertEqual(
                controls["panel.emptyState.openSettings"]?.title, kind.actionTitle,
                "\(kind) shows exactly its own action")
        }
    }

    // MARK: Usage cards

    private func caseName(_ quota: AccountQuotaState) -> String {
        switch quota {
        case .notConnected: return "notConnected"
        case .notProvided: return "notProvided"
        case .loading: return "loading"
        case .current: return "current"
        case .noRecentValue: return "noRecentValue"
        case .unauthorized: return "unauthorized"
        case .forbidden: return "forbidden"
        case .unavailable: return "unavailable"
        case .failed: return "failed"
        }
    }

    /// One card per quota state, each from the presenter the overview uses.
    /// `notConnected` appears twice: on a connected account it is the
    /// connected-without-quota card ("Wird abgerufen …"); on a signed-out
    /// account the card is hidden and the footer asks for a sign-in.
    private func usageCases() throws
        -> [(label: String, id: String, signIn: AccountSignInState, quota: AccountQuotaState)]
    {
        let now = Date()
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 38, windowMinutes: 300, resetsAt: now.addingTimeInterval(7_200)))
        let week = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 71.5, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(300_000)))
        let money = try XCTUnwrap(AccountMoney(amount: 110, currency: "CNY"))
        let old = now.addingTimeInterval(-3_600)
        return [
            ("connected-without-quota", "openrouter", .keyStored, .notConnected),
            ("notProvided", "grok", .credentialFound, .notProvided),
            ("loading", "openrouter", .keyStored, .loading),
            (
                "current-windows-fresh", "claude", .signedIn(plan: "Max"),
                .current(.windows([window, week]), observedAt: now)
            ),
            // Older than 15 minutes: dimmed bars, the "Stand" line and the
            // refresh hint, the tallest single card.
            (
                "current-windows-stale", "claude", .signedIn(plan: "Max"),
                .current(.windows([window, week]), observedAt: old)
            ),
            ("current-balance", "deepseek", .keyStored, .current(.balance([money]), observedAt: now)),
            (
                "current-creditLimit", "openrouter", .keyStored,
                .current(
                    .creditLimit(
                        limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                        resetPeriod: .monthly), observedAt: now)
            ),
            ("noRecentValue", "claude", .signedIn(plan: "Pro"), .noRecentValue),
            ("unauthorized", "kimi", .keyStored, .unauthorized),
            ("unavailable", "deepseek", .keyStored, .unavailable),
            ("failed", "openrouter", .keyStored, .failed),
            ("notConnected-signedOut", "codex", .signedOut, .notConnected),
            // Plan P2: a stored key the Keychain would not hand over without
            // asking. The last reading must not show through.
            (
                "keyInaccessible", "openrouter", .keyInaccessible,
                .current(
                    .creditLimit(
                        limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                        resetPeriod: .monthly), observedAt: now)
            ),
        ]
    }

    func testEveryUsageCardQuotaStateRendersInsideTheOverview() throws {
        let cases = try usageCases()
        let all: Set = [
            "notConnected", "notProvided", "loading", "current", "noRecentValue",
            "unauthorized", "unavailable", "failed",
        ]
        XCTAssertEqual(Set(cases.map { caseName($0.quota) }), all, "a quota state is missing")
        // A single card must fit the overview's default window, the size it
        // opens at before the panel controller measures it.
        let budget = UsageOverviewLayout.height - UsageOverviewLayout.chromeHeight
        for usage in cases {
            let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: usage.id))
            let content = UsageOverviewPresenter.content(
                accounts: [(descriptor, usage.signIn, usage.quota)])
            let body = UsageOverviewBody(content: content, onSignInSettings: {})
            let size = fittingSize(body, width: UsageOverviewLayout.width)
            XCTAssertLessThanOrEqual(size.width, UsageOverviewLayout.width, usage.label)
            XCTAssertLessThanOrEqual(
                size.height, budget,
                "\(usage.label) needs \(size.height) pt of \(budget)")
            let controls = host(
                body,
                size: NSSize(
                    width: UsageOverviewLayout.width,
                    height: budget)
            ).controls
            if usage.signIn == .keyInaccessible {
                let card = try XCTUnwrap(content.cards.first, "\(usage.label) keeps its card")
                XCTAssertTrue(card.metrics.isEmpty, usage.label)
                assertLabel(card.accessibilityLabel, usage.label)
                XCTAssertTrue(card.note?.hasPrefix("Zugriff nicht erlaubt") == true, usage.label)
                XCTAssertEqual(
                    controls["usage.signInSettings"]?.title,
                    UsageOverviewContent.authorizationLinkTitle,
                    "\(usage.label) leads to the authorization, not a sign-in")
            } else if usage.signIn.isConnected {
                let card = try XCTUnwrap(content.cards.first, "\(usage.label) shows a card")
                if case .current(.windows, _) = usage.quota {
                    XCTAssertEqual(
                        card.note != nil, usage.label.hasSuffix("-stale"),
                        "\(usage.label): the refresh hint only on stale windows")
                }
                assertLabel(card.accessibilityLabel, usage.label)
                XCTAssertTrue(card.accessibilityLabel.contains(card.name), usage.label)
                XCTAssertFalse(
                    card.note == nil && card.metrics.isEmpty,
                    "\(usage.label) card says nothing about its limit")
                XCTAssertNil(
                    controls["usage.signInSettings"],
                    "\(usage.label) never asks for a sign-in that exists")
            } else {
                XCTAssertTrue(content.cards.isEmpty, "\(usage.label) is hidden")
                XCTAssertEqual(
                    controls["usage.signInSettings"]?.title,
                    UsageOverviewContent.settingsLinkTitle, usage.label)
            }
        }
    }

    // MARK: Onboarding self-test

    /// A self-test that does not finish until the test releases it, so the
    /// page can be photographed while it runs.
    private final class HeldSelfTest: OnboardingSelfTesting, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func run() async -> OnboardingSelfTestReport {
            await withCheckedContinuation { continuation in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
            return OnboardingSelfTestReport(checks: [], duration: 0)
        }

        func release() {
            lock.lock()
            released = true
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume()
        }
    }

    private func caseName(_ summary: OnboardingSelfTestSummary) -> String {
        switch summary {
        case .notRun: return "notRun"
        case .running: return "running"
        case .passed: return "passed"
        case .failed: return "failed"
        case .integrationDeclined: return "integrationDeclined"
        }
    }

    /// The fixture's page, with `setup` in place of the fixture's own model.
    private func onboardingView(_ fixture: OnboardingFixture, setup: OnboardingSetupModel)
        -> OnboardingView
    {
        OnboardingView(
            setup: setup, model: fixture.model, loginStart: fixture.model.loginStart,
            accounts: fixture.accounts,
            ax: fixture.ax, screenRecording: fixture.screenRecording,
            signingStatus: fixture.signingStatus,
            actions: OnboardingActions(
                requestAccessibility: {}, requestScreenRecording: {},
                openAutomationSettings: {}, openLoginItemSettings: {}, openSettings: { _ in }),
            onComplete: {})
    }

    func testEveryOnboardingSelfTestStateRendersWithoutScrolling() async {
        let size = OnboardingWindowLayout.minimumContentSize
        var rendered: Set<String> = []

        let stateControls: Set = [
            "onboarding.rerunSelfTest", "onboarding.openSettingsAfterFailure",
            "onboarding.openSettingsAfterDecline",
        ]
        func check(
            _ view: OnboardingView, _ state: String, speaks expected: String,
            controls expectedControls: Set<String>
        ) {
            let (hosted, controls) = host(
                view.background(Color(nsColor: .windowBackgroundColor)),
                size: size, settle: 0.4)
            for scroll in scrollViews(in: hosted) {
                guard let document = scroll.documentView else { continue }
                XCTAssertLessThanOrEqual(
                    document.frame.height, scroll.contentView.bounds.height + 1,
                    "\(state) scrolls in the smallest window")
            }
            assertLabel(expected, state)
            XCTAssertEqual(
                Set(controls.keys).intersection(stateControls), expectedControls,
                "\(state) renders its own self-test row")
        }

        let running = L10n.text("onboarding.test.running", default: "Lokaler Test läuft …")

        // notRun: the features page starts the test as it appears, so the
        // state is left before the first frame. Rendering it must show the
        // running row, never an empty or a success row.
        do {
            let fixture = OnboardingFixture(step: .features)
            let held = HeldSelfTest()
            releases.append(held.release)
            let setup = OnboardingSetupModel(
                settingsStore: fixture.store, selfTestService: held,
                integration: fixture.integration)
            rendered.insert(caseName(setup.selfTest))
            check(onboardingView(fixture, setup: setup), "notRun", speaks: running, controls: [])
            XCTAssertEqual(setup.selfTest, .running, "the page starts the test on appear")
            rendered.insert(caseName(setup.selfTest))
        }

        // passed, failed
        for passes in [true, false] {
            let fixture = OnboardingFixture(step: .features, selfTestPasses: passes)
            await fixture.setup.runSelfTest()
            rendered.insert(caseName(fixture.setup.selfTest))
            let expected =
                passes
                ? stem(L10n.text("onboarding.test.passed", default: "Lokaler Test bestanden (%.2f s)"))
                : stem(
                    L10n.text(
                        "onboarding.test.failed",
                        default: "Lokaler Test nicht bestanden: %@"))
            check(
                fixture.view, caseName(fixture.setup.selfTest), speaks: expected,
                controls: passes
                    ? []
                    : ["onboarding.rerunSelfTest", "onboarding.openSettingsAfterFailure"])
        }

        // integrationDeclined
        do {
            let fixture = OnboardingFixture(step: .features)
            fixture.setup.setIntegrationConsent(false)
            await fixture.setup.runSelfTest()
            rendered.insert(caseName(fixture.setup.selfTest))
            check(
                fixture.view, "integrationDeclined",
                speaks: L10n.text(
                    "onboarding.test.declined",
                    default: "Ohne Einbindung kommt kein Status an."),
                controls: ["onboarding.openSettingsAfterDecline"])
        }

        XCTAssertEqual(rendered, ["notRun", "running", "passed", "failed", "integrationDeclined"])
    }

    // MARK: Provider sign-in states

    /// A login or logout that does not end until the test releases it.
    private final class HeldCommand: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func wait() async {
            await withCheckedContinuation { continuation in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                } else {
                    continuations.append(continuation)
                    lock.unlock()
                }
            }
        }

        func release() {
            lock.lock()
            released = true
            let pending = continuations
            continuations = []
            lock.unlock()
            pending.forEach { $0.resume() }
        }
    }

    private func caseName(_ signIn: AccountSignInState) -> String {
        switch signIn {
        case .unknown: return "unknown"
        case .signedOut: return "signedOut"
        case .signedIn: return "signedIn"
        case .credentialFound: return "credentialFound"
        case .keyStored: return "keyStored"
        case .clientMissing: return "clientMissing"
        case .checkFailed: return "checkFailed"
        case .legacyCredentialFound: return "legacyCredentialFound"
        case .keyInaccessible: return "keyInaccessible"
        case .notCheckable: return "notCheckable"
        }
    }

    /// An accounts model that touches nothing real: in-memory secrets, no
    /// network, no CLI, every login and logout held by `held`.
    private func accounts(
        executables: Set<String> = ["claude", "codex"],
        status: (exitCode: Int32, stdout: String, stderr: String)?,
        credentialFile: String? = nil,
        secrets: [String: String] = [:],
        inaccessible: Set<String> = [],
        accepting: Bool = false,
        held: HeldCommand
    ) -> AccountsModel {
        AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(secrets, inaccessible: inaccessible),
                fetcher: AccountBalanceFetcher(
                    transport: accepting ? AcceptingTransport() : RefusingTransport()),
                executablePath: { executables.contains($0) ? "/bin/\($0)" : nil },
                runStatus: { _, _ in status },
                homeFileExists: { $0 == credentialFile },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in
                    await held.wait(); return .exited(0)
                },
                runLogout: { _, _, _ in
                    await held.wait(); return .exited(0)
                },
                runKeyHandOver: { _, _, _ in
                    await held.wait(); return .exited(0)
                }))
    }

    private final class RefusingTransport: AccountHTTPTransport, @unchecked Sendable {
        func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
            (401, Data("{}".utf8))
        }
    }

    /// Answers every balance request with an OpenRouter key reading.
    private final class AcceptingTransport: AccountHTTPTransport, @unchecked Sendable {
        func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
            (200, Data(#"{"data":{"limit":20,"limit_remaining":7.15,"usage":12.85}}"#.utf8))
        }
    }

    func testEveryProviderSignInStateRendersItsRowAndDetailSheet() async throws {
        let signedIn = (
            exitCode: Int32(0), stdout: #"{"loggedIn":true,"subscriptionType":"max"}"#,
            stderr: ""
        )
        let signedOut = (exitCode: Int32(1), stdout: "", stderr: "Not logged in")

        struct Case {
            let label: String
            let id: String
            let model: AccountsModel
            let expected: String?
        }
        var cases: [Case] = []
        func held() -> HeldCommand {
            let command = HeldCommand()
            releases.append(command.release)
            return command
        }

        let unknown = accounts(status: signedIn, held: held())
        cases.append(Case(label: "unknown", id: "claude", model: unknown, expected: "unknown"))

        let pairs: [(String, String, AccountsModel)] = [
            ("signedIn", "claude", accounts(status: signedIn, held: held())),
            ("signedOut", "codex", accounts(status: signedOut, held: held())),
            (
                "credentialFound", "grok",
                accounts(
                    executables: ["grok"], status: nil, credentialFile: ".grok/auth.json",
                    held: held())
            ),
            (
                "keyStored", "openrouter",
                accounts(status: nil, secrets: ["openrouter": "sk-test"], held: held())
            ),
            ("clientMissing", "claude", accounts(executables: [], status: nil, held: held())),
            ("checkFailed", "claude", accounts(status: nil, held: held())),
            // Qwen's OAuth cache of the discontinued free tier, no key stored.
            (
                "legacyCredentialFound", "qwen",
                accounts(status: nil, credentialFile: ".qwen/oauth_creds.json", held: held())
            ),
            // A stored key that cannot be read without asking (plan P2).
            (
                "keyInaccessible", "openrouter",
                accounts(
                    status: nil, secrets: ["openrouter": "sk-test"], inaccessible: ["openrouter"],
                    held: held())
            ),
        ]
        for (label, id, model) in pairs {
            await model.performRefresh(force: true)
            cases.append(Case(label: label, id: id, model: model, expected: label))
        }

        let signingIn = accounts(status: signedOut, held: held())
        await signingIn.performRefresh(force: true)
        signingIn.startCLISignIn("codex")
        XCTAssertTrue(signingIn.signingIn.contains("codex"), "the held login is running")
        cases.append(Case(label: "signingIn", id: "codex", model: signingIn, expected: nil))

        let signingOut = accounts(status: signedIn, held: held())
        await signingOut.performRefresh(force: true)
        signingOut.startCLISignOut("claude")
        XCTAssertTrue(signingOut.signingOut.contains("claude"), "the held logout is running")
        cases.append(Case(label: "signingOut", id: "claude", model: signingOut, expected: nil))

        // Two methods per account (P7): the states of the sign-in and the
        // key side by side, each named by what the method reads as.
        let twoMethods: [(String, String, AccountsModel)] = [
            // No CLI or OAuth sign-in documented, no key: the key-page
            // sign-in and an empty field.
            ("none", "deepseek", accounts(status: nil, held: held())),
            // A verified sign-in next to a stored (unverifiable) key.
            (
                "both", "claude",
                accounts(status: signedIn, secrets: ["claude#key": "sk-ant"], held: held())
            ),
            // The balance endpoint accepted the key: the one verified key.
            (
                "keyVerified", "openrouter",
                accounts(status: nil, secrets: ["openrouter": "sk-or"], accepting: true, held: held())
            ),
            // The endpoint rejected it: stored, named as rejected, no check.
            (
                "keyRejected", "openrouter",
                accounts(status: nil, secrets: ["openrouter": "sk-or"], held: held())
            ),
            // A TUI-only client that is installed: the Terminal button, no check.
            (
                "notCheckable", "qwen",
                accounts(executables: ["qwen"], status: nil, held: held())
            ),
        ]
        for (label, id, model) in twoMethods {
            await model.performRefresh(force: true)
            cases.append(Case(label: label, id: id, model: model, expected: nil))
        }
        let handingOver = accounts(status: signedOut, secrets: ["codex#key": "sk-oai"], held: held())
        await handingOver.performRefresh(force: true)
        XCTAssertTrue(handingOver.canHandKeyToClient("codex"))
        Task { await handingOver.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn) }
        let handOverDeadline = Date().addingTimeInterval(5)
        while !handingOver.handingOverKey.contains("codex"), Date() < handOverDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(handingOver.handingOverKey.contains("codex"), "the held hand-over is running")
        cases.append(Case(label: "handingOver", id: "codex", model: handingOver, expected: nil))

        var covered: Set<String> = []
        // The page column at the smallest settings window with the widest sidebar.
        let pageSize = NSSize(
            width: SettingsWindowLayout.minimumWidth - SettingsWindowLayout.sidebarMaximumWidth,
            height: SettingsWindowLayout.minimumHeight)
        let settings = makeIsolatedSettingsModel()
        // The one control the row offers for its account in each state. An
        // unchecked row shows only a spinner, and a missing program sits in
        // the collapsed "Nicht installiert" group.
        // A key AISM may not read without asking offers the authorization
        // and the sheet, where „Entfernen“ and „Ersetzen“ stay (plan P2).
        let rowControl: [String: Set<String>] = [
            "unknown": [], "signedIn": ["providers.details.claude"],
            "signedOut": ["providers.signIn.codex", "providers.details.codex"],
            "credentialFound": ["providers.details.grok"],
            "keyStored": ["providers.details.openrouter"],
            "clientMissing": ["providers.details.claude"],
            "checkFailed": ["providers.signIn.claude", "providers.details.claude"],
            // Terminal route without the program: the sheet, not a dead button.
            "legacyCredentialFound": ["providers.details.qwen"],
            "signingIn": ["providers.cancelSignIn.codex"],
            "signingOut": ["providers.details.claude"],
            "keyInaccessible": ["providers.authorize.openrouter", "providers.details.openrouter"],
            "none": ["providers.signIn.deepseek", "providers.details.deepseek"],
            "both": ["providers.details.claude"],
            "keyVerified": ["providers.details.openrouter"],
            "keyRejected": ["providers.details.openrouter"],
            "notCheckable": ["providers.signIn.qwen", "providers.details.qwen"],
            // Nothing to cancel: the client reads its stdin and ends on its own.
            "handingOver": [],
        ]
        XCTAssertEqual(Set(rowControl.keys), Set(cases.map(\.label)))
        for item in cases {
            let account = try XCTUnwrap(item.model.account(id: item.id), item.label)
            if let expected = item.expected {
                XCTAssertEqual(caseName(account.signIn), expected, "\(item.label) fixture")
                covered.insert(caseName(account.signIn))
            }
            let row = try XCTUnwrap(
                ProviderSettingsProjection.rows(
                    accounts: item.model.accounts, integrations: settings.providerIntegrations
                )
                .first { $0.id == item.id }, item.label)

            // The settings page: the row is spoken with its name and state, and
            // no row pushes the page wider than its column. Rows of programs
            // that are not installed sit in a collapsed group and are checked
            // through the detail sheet below.
            let (page, pageControls) = host(
                ProvidersSettingsPage(model: settings, accounts: item.model),
                size: pageSize, settle: 0.3)
            for scroll in scrollViews(in: page) {
                guard let document = scroll.documentView else { continue }
                XCTAssertLessThanOrEqual(
                    document.frame.width, scroll.contentView.bounds.width + 1,
                    "\(item.label) row overflows the page column")
            }
            // The row combines name and status text into its spoken label.
            assertLabel(row.name, "\(item.label) row")
            assertLabel(row.statusText, "\(item.label) row")
            let ownControls = Set(pageControls.keys.filter { $0.hasSuffix(".\(item.id)") })
            XCTAssertEqual(ownControls, rowControl[item.label] ?? [], "\(item.label) row control")

            // The detail sheet keeps its fixed width and fits the smallest window.
            let sheet = ProviderDetailSheet(row: row, accounts: item.model) {}
            let sheetSize = fittingSize(sheet, width: 460)
            XCTAssertLessThanOrEqual(sheetSize.width, 460, item.label)
            XCTAssertLessThanOrEqual(
                sheetSize.height, SettingsWindowLayout.minimumHeight,
                "\(item.label) sheet needs \(sheetSize.height) pt")
            let sheetControls = Set(
                host(
                    sheet,
                    size: NSSize(
                        width: 460, height: SettingsWindowLayout.minimumHeight)
                ).controls.keys)
            XCTAssertTrue(sheetControls.contains("detail.done"), "\(item.label) sheet")
            switch item.label {
            case "signingOut":
                // „Neu anmelden“ stays, no second „Abmelden“ while one runs,
                // and the key section waits.
                XCTAssertEqual(
                    sheetControls, ["detail.signIn", "detail.consoleSignIn", "detail.done"],
                    "signingOut sheet")
                XCTAssertEqual(item.model.actionMessage(for: item.id), "Claude: Abmelden läuft …")
            case "signingIn":
                XCTAssertEqual(
                    sheetControls, ["detail.cancelSignIn", "detail.done"],
                    "signingIn sheet")
            case "keyInaccessible":
                // The stored key stays present: authorize or remove, never an
                // empty field asking for a new one.
                XCTAssertTrue(sheetControls.contains("detail.authorizeKey"), "keyInaccessible sheet")
                XCTAssertTrue(sheetControls.contains("detail.removeKey"), "keyInaccessible sheet")
                XCTAssertTrue(sheetControls.contains("detail.replaceKey"), "keyInaccessible sheet")
                XCTAssertFalse(sheetControls.contains("detail.saveKey"), "keyInaccessible sheet")
                XCTAssertEqual(ProviderDetailSheet.keyStateText(account), "Zugriff nicht erlaubt")
            case "none":
                // The key-page sign-in (route c) above the key field.
                XCTAssertEqual(
                    sheetControls,
                    ["detail.keyPageSignIn", "detail.saveKey", "detail.done", "detail.instances.add"],
                    "none sheet")
                XCTAssertEqual(ProviderDetailSheet.signInStateText(account), "Nicht angemeldet")
            case "both":
                XCTAssertEqual(
                    sheetControls,
                    [
                        "detail.signIn", "detail.consoleSignIn", "detail.signOut",
                        "detail.removeKey", "detail.replaceKey", "detail.done",
                        "detail.organization.add",
                    ], "both sheet")
                XCTAssertTrue(account.isSignInVerified)
                XCTAssertFalse(account.isKeyVerified, "a storedOnly key never verifies")
                XCTAssertTrue(ProviderDetailSheet.keyStateText(account).hasPrefix("Gespeichert, nicht geprüft"))
            case "keyStored":
                XCTAssertFalse(account.isVerified, "a refused key is not verified")
                XCTAssertEqual(
                    ProviderDetailSheet.keyStateText(account),
                    "Abgelehnt: OpenRouter hat den Schlüssel nicht angenommen.")
            case "keyVerified":
                XCTAssertTrue(account.isKeyVerified)
                XCTAssertEqual(
                    ProviderDetailSheet.keyStateText(account),
                    "Geprüft: OpenRouter hat den Schlüssel angenommen.")
                XCTAssertEqual(row.statusText, "Angemeldet · API-Schlüssel")
                XCTAssertEqual(
                    sheetControls,
                    [
                        "detail.removeKey", "detail.replaceKey", "detail.done",
                        "detail.organization.add", "detail.instances.add",
                    ], "keyVerified sheet")
            case "keyRejected":
                XCTAssertFalse(account.isVerified)
                XCTAssertEqual(row.statusText, "Schlüssel abgelehnt")
                XCTAssertEqual(
                    ProviderDetailSheet.keyStateText(account),
                    "Abgelehnt: OpenRouter hat den Schlüssel nicht angenommen.")
            case "notCheckable":
                XCTAssertEqual(account.cliSignIn, .notCheckable)
                XCTAssertEqual(
                    sheetControls,
                    ["detail.terminalSignIn", "detail.saveKey", "detail.done", "detail.instances.add"],
                    "notCheckable sheet")
                XCTAssertEqual(ProviderDetailSheet.signInStateText(account), "Anmeldung nicht prüfbar")
                XCTAssertEqual(row.statusText, "Anmeldung nicht prüfbar")
            case "handingOver":
                // The key section shows the hand-over running, nothing else
                // can start and nothing cancels it.
                XCTAssertEqual(sheetControls, ["detail.done"], "handingOver sheet")
                XCTAssertEqual(
                    item.model.actionMessage(for: item.id),
                    "Codex: Schlüssel wird an codex übergeben …")
            default:
                break
            }
        }
        XCTAssertEqual(
            covered,
            [
                "unknown", "signedOut", "signedIn", "credentialFound",
                "keyStored", "clientMissing", "checkFailed",
                "legacyCredentialFound", "keyInaccessible",
            ])
    }

    /// Plan F1 (S-12): a verifiable key whose check failed or found no
    /// quota names that outcome; only an unchecked key says "noch nicht
    /// geprüft".
    func testAVerifiableKeyNamesAFailedOrUnavailableCheck() throws {
        let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "openrouter"))
        func text(_ quota: AccountQuotaState) -> String {
            ProviderDetailSheet.keyStateText(
                AccountsModel.Account(
                    descriptor: descriptor, cliSignIn: .signedOut, key: .stored, quota: quota))
        }
        XCTAssertEqual(text(.failed), "Gespeichert. Abruf fehlgeschlagen.")
        XCTAssertEqual(text(.unavailable), "Gespeichert. Kontingent derzeit nicht verfügbar.")
        for quota: AccountQuotaState in [.notConnected, .notProvided, .noRecentValue] {
            XCTAssertEqual(text(quota), "Gespeichert, noch nicht geprüft.", "\(quota)")
        }
    }

    // MARK: Signal dots

    func testEverySignalStateDotRendersInABoardRowThatSpeaksItsState() {
        for state in SessionSignalState.allCases {
            let label = SessionBoardLabels.status(state)
            let row = SessionBoardRow(
                id: "matrix", signalState: state, statusLabel: label,
                sessionTitle: "Matrix", sessionSubtitle: "~/project",
                windowLabel: "Terminal", durationText: "2 min")
            let snapshot = SessionBoardSnapshot(
                rows: [row], legend: SessionBoardProjection.emptyLegend(), sessionCount: 1)
            let board = SessionBoardView(
                snapshot: snapshot, emptyState: nil, animates: true,
                actions: .inert)
            let (hosted, controls) = host(board, size: SessionBoardLayout.size)
            XCTAssertLessThanOrEqual(
                hosted.fittingSize.width, SessionBoardLayout.width,
                "\(state)")
            XCTAssertLessThanOrEqual(
                hosted.fittingSize.height, SessionBoardLayout.height,
                "\(state)")
            // The row speaks "Fenster öffnen: <title>, <status>".
            assertLabel(label, "\(state)")
            XCTAssertNotNil(controls["board.row.matrix"], "\(state) row rendered")

            // The dot alone, as a labelled button: its footprint is the slot
            // the status column reserves for it.
            let dot = SignalButton(
                style: BeaconStyleFactory.style(for: state, reduceMotion: false),
                diameter: 8, label: label, action: {},
                symbol: SignalSymbolFactory.spec(for: state, reduceMotion: false))
            let dotView = host(dot, size: NSSize(width: 16, height: 16)).view
            XCTAssertLessThanOrEqual(
                dotView.fittingSize.width, SessionBoardLayout.statusColumnWidth,
                "\(state)")
            XCTAssertLessThanOrEqual(
                dotView.fittingSize.height, SessionBoardLayout.rowHeight,
                "\(state)")
        }
    }
}
