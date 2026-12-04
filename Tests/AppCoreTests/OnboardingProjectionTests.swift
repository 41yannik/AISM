import XCTest
import AdapterCore
import DomainCore
import InstallerKit
import UIModel
@testable import AppCore

final class OnboardingProjectionTests: XCTestCase {
    private func rows(
        ax: AXTrustState = .granted, screen: Bool = true,
        login: LoginStartState = .enabled, signal: SignalPresentation = .dot
    ) -> [String: OnboardingFeatureRow] {
        let all = OnboardingFeaturesProjection.rows(
            accessibility: ax, screenRecordingGranted: screen,
            loginStart: login, signalPresentation: signal)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.feature.kind.rawValue, $0) })
    }

    func testEveryFeatureGetsExactlyOneRowInOrder() {
        let all = OnboardingFeaturesProjection.rows(
            accessibility: .granted, screenRecordingGranted: true,
            loginStart: .enabled, signalPresentation: .dot)
        XCTAssertEqual(all.map(\.feature.kind), OnboardingFeature.Kind.allCases)
    }

    func testWindowJumpFollowsTheLiveAccessibilityState() {
        XCTAssertEqual(rows(ax: .granted)["windowJump"]?.status, .granted)
        XCTAssertEqual(rows(ax: .denied)["windowJump"]?.status, .notGranted)
        XCTAssertEqual(rows(ax: .unknown)["windowJump"]?.status, .checking)
    }

    /// Automation cannot be read without the Apple-events entitlement, so the
    /// row must never claim granted or denied.
    func testTerminalTabNeverFakesAStatus() {
        for ax in [AXTrustState.granted, .denied, .unknown] {
            let row = rows(ax: ax)["terminalTab"]
            XCTAssertEqual(row?.status, .askedOnUse)
            XCTAssertEqual(row?.statusText, "Frage erscheint beim ersten Sprung")
        }
    }

    func testScreenRecordingCarriesTheRestartNoteOnlyWhileMissing() {
        XCTAssertEqual(rows(screen: false)["windowTitles"]?.status, .notGranted)
        XCTAssertEqual(
            rows(screen: false)["windowTitles"]?.note,
            OnboardingFeaturesProjection.restartNote)
        XCTAssertEqual(rows(screen: true)["windowTitles"]?.status, .granted)
        XCTAssertNil(rows(screen: true)["windowTitles"]?.note)
    }

    func testLoginStartStatesAreTold() {
        XCTAssertEqual(rows(login: .enabled)["startAtLogin"]?.statusText, "An")
        XCTAssertEqual(rows(login: .disabled)["startAtLogin"]?.statusText, "Aus")
        XCTAssertEqual(rows(login: .requiresApproval)["startAtLogin"]?.status, .awaitingApproval)
        XCTAssertEqual(rows(login: .notSupported)["startAtLogin"]?.status, .unavailable)
    }

    func testSignalPresentationShowsTheCurrentChoice() {
        XCTAssertEqual(rows(signal: .dot)["signalPresentation"]?.statusText, "Punkte")
        XCTAssertEqual(rows(signal: .symbol)["signalPresentation"]?.statusText, "Symbole")
    }

    // MARK: Tools

    private func account(_ id: String, _ signIn: AccountSignInState) -> AccountsModel.Account {
        AccountsModel.Account(
            descriptor: UsageAccountCatalog.descriptor(id: id)!, signIn: signIn, quota: .notConnected)
    }

    func testToolsListsDetectedClientsAndSeparatesNotInstalled() {
        let overview = OnboardingToolsProjection.overview(
            accounts: [
                account("claude", .signedIn(plan: "Pro")),
                account("codex", .signedOut),
                account("kilo", .clientMissing),
            ],
            integrations: [
                ProviderIntegrationResult(provider: "opencode", state: .configured),
                ProviderIntegrationResult(provider: "cline", state: .notDetected),
            ])
        func state(_ id: String) -> OnboardingToolRow.State? {
            overview.rows.first { $0.id == id }?.state
        }
        XCTAssertEqual(state("claude"), .signedIn)
        XCTAssertEqual(state("codex"), .detected)
        XCTAssertEqual(state("opencode"), .detected)
        XCTAssertEqual(state("kilo"), .notInstalled)
        XCTAssertEqual(state("cline"), .notInstalled)
        XCTAssertTrue(overview.hasDetectedTool)
        XCTAssertEqual(
            Set(overview.detected.map(\.id)).isDisjoint(
                with: Set(overview.notInstalled.map(\.id))), true)
    }

    func testAccountsWithoutAClientAreNotTools() {
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "openrouter")?.clientProviderID)
        let overview = OnboardingToolsProjection.overview(
            accounts: [account("openrouter", .keyStored), account("deepseek", .clientMissing)],
            integrations: [])
        XCTAssertNil(overview.rows.first { $0.id == "openrouter" })
        XCTAssertEqual(
            overview.rows.first { $0.id == "deepseek" }?.state, .notInstalled,
            "an account that belongs to a client still lists that client")
    }

    /// Onboarding shows the version number only; the raw `--version` line
    /// stays in the integration result for diagnostics.
    func testToolVersionIsShownAsTheNumberOnly() {
        let raw = "2.1.287 (Claude Code)"
        let integration = ProviderIntegrationResult(
            provider: "claude-code", state: .configured, detectedVersion: raw)
        let overview = OnboardingToolsProjection.overview(
            accounts: [account("claude", .signedIn(plan: "Pro"))], integrations: [integration])
        XCTAssertEqual(overview.rows.first { $0.id == "claude" }?.version, "2.1.287")
        XCTAssertEqual(integration.detectedVersion, raw)
    }

    func testNothingDetectedIsStatedByTheOverview() {
        let overview = OnboardingToolsProjection.overview(accounts: [], integrations: [])
        XCTAssertFalse(overview.hasDetectedTool)
        XCTAssertFalse(overview.rows.isEmpty, "known tools are still listed as not installed")
    }

    /// An unchecked or unreadable account is not evidence that a client exists.
    /// It must not turn a provider into a found tool; a checked sign-in still
    /// lands on `.signedIn`, and the catalog row keeps listing the client.
    func testUncheckedAccountsAreNotEvidenceOfAClient() {
        let overview = OnboardingToolsProjection.overview(
            accounts: [
                account("claude", .signedIn(plan: "Pro")),
                account("deepseek", .unknown),
                account("zai", .checkFailed),
            ],
            integrations: [])
        XCTAssertEqual(overview.rows.first { $0.id == "claude" }?.state, .signedIn)
        XCTAssertEqual(
            overview.rows.first { $0.id == "deepseek" }?.state, .notInstalled,
            "an unchecked account is not a found tool")
        XCTAssertFalse(
            overview.rows.contains { $0.id == "zai" },
            "a failed check adds no account row")
        XCTAssertEqual(overview.rows.first { $0.id == "glm" }?.state, .notInstalled)
        XCTAssertEqual(overview.detected.map(\.id), ["claude"])
    }

    /// A refresh marks the providers that document no sign-in outside their own
    /// app as `.signedOut`. That state was never checked against a client, so it
    /// must not turn Cursor, Antigravity, DeepSeek or Z.ai into a found tool
    /// (rule 1). A capability with a check of its own still counts.
    func testSignedOutWithoutACheckIsNotEvidenceOfAClient() {
        for id in ["deepseek", "zai"] {
            XCTAssertNil(UsageAccountCatalog.descriptor(id: id)?.signInCapability.check, id)
        }
        let overview = OnboardingToolsProjection.overview(
            accounts: [
                account("deepseek", .signedOut), account("zai", .signedOut),
                account("codex", .signedOut),
            ],
            integrations: [])
        // The Z.ai account belongs to the `glm` catalog row, so `zai` is checked there.
        for id in ["cursor", "antigravity", "deepseek", "glm"] {
            XCTAssertEqual(overview.rows.first { $0.id == id }?.state, .notInstalled, id)
        }
        XCTAssertEqual(
            overview.rows.first { $0.id == "codex" }?.state, .detected,
            "Codex has a check of its own, so its signed-out state is evidence")
        XCTAssertEqual(overview.detected.map(\.id), ["codex"])
    }

    /// Plan F8: an unverified sign-in reads as an installed tool whose
    /// sign-in is not confirmed, never as signed in.
    func testAnUnverifiedGroupIsDetectedNotSignedIn() {
        XCTAssertEqual(OnboardingToolsProjection.state(of: .unverified), .detected)
    }

    /// A client the check could not find is evidence: the client is missing.
    func testAConfirmedMissingClientIsNotInstalled() {
        let overview = OnboardingToolsProjection.overview(
            accounts: [account("claude", .clientMissing)], integrations: [])
        XCTAssertEqual(overview.rows.first { $0.id == "claude" }?.state, .notInstalled)
        XCTAssertFalse(overview.hasDetectedTool)
    }

    /// Plan F8: a missing Terminal-login client stays connectable by key in
    /// the settings, but the tools page does not list it as found.
    func testAMissingTerminalClientWithoutACheckIsNotAFoundTool() {
        let overview = OnboardingToolsProjection.overview(
            accounts: ["qwen", "kimi", "mistral"].map { account($0, .clientMissing) },
            integrations: [])
        for id in ["qwen", "kimi", "mistral"] {
            XCTAssertEqual(overview.rows.first { $0.id == id }?.state, .notInstalled, id)
        }
        XCTAssertFalse(overview.hasDetectedTool)
    }

    func testToolsLegendExplainsEveryStatusWordShownAndNothingElse() {
        let overview = OnboardingToolsProjection.overview(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(provider: "claude-code", state: .configured),
                ProviderIntegrationResult(provider: "codex", state: .missing),
                ProviderIntegrationResult(provider: "droid", state: .degraded),
                ProviderIntegrationResult(provider: "grok", state: .blocked),
                ProviderIntegrationResult(provider: "cline", state: .notDetected),
            ])
        XCTAssertEqual(
            overview.legend.map(\.term),
            [
                "Statusquelle verbunden", "Statusquelle nicht eingerichtet",
                "Statusquelle eingeschränkt", "Statusquelle blockiert",
            ])
        XCTAssertEqual(
            overview.legend.map(\.label),
            [
                "Statusquelle verbunden", "Nicht eingerichtet", "Eingeschränkt", "Blockiert",
            ], "the shared prefix is said once")
        let shown = Set(overview.detected.map(\.detail))
        for entry in overview.legend {
            XCTAssertTrue(shown.contains(entry.term), "\(entry.term) is not on any row")
            XCTAssertFalse(entry.explanation.isEmpty)
        }
        XCTAssertFalse(
            overview.legend.contains { $0.term == "Nicht erkannt" },
            "not installed tools need no explanation")
    }

    func testToolsLegendOnlyListsWordsThatAppear() {
        let overview = OnboardingToolsProjection.overview(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(provider: "claude-code", state: .configured),
                ProviderIntegrationResult(provider: "codex", state: .unchanged),
            ])
        XCTAssertEqual(overview.legend.map(\.term), ["Statusquelle verbunden"])
        let missingOnly = OnboardingToolsProjection.overview(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(provider: "codex", state: .missing)
            ])
        XCTAssertEqual(
            missingOnly.legend.map(\.label), ["Statusquelle nicht eingerichtet"],
            "the first word shown is always the full one")
        XCTAssertTrue(
            OnboardingToolsProjection.overview(accounts: [], integrations: [])
                .legend.isEmpty)
    }

    /// A written hook is not a received signal (correctness first): the
    /// explanation of "verbunden" must not claim that anything has arrived.
    func testConnectedExplanationClaimsNoReceivedSignal() throws {
        let overview = OnboardingToolsProjection.overview(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(provider: "claude-code", state: .configured)
            ])
        let text = try XCTUnwrap(overview.legend.first).explanation.lowercased()
        for claim in ["empfängt", "kommt an", "kommen an", "live"] {
            XCTAssertFalse(text.contains(claim), claim)
        }
    }

    /// Degraded comes from configuration evidence (e.g. a broken relay
    /// target), not from observed reception, so it must not speak of signals.
    func testDegradedExplanationDescribesTheConfigurationNotReception() throws {
        let overview = OnboardingToolsProjection.overview(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(
                    provider: "claude-code", state: .degraded,
                    reason: .brokenRelayTarget)
            ])
        let entry = try XCTUnwrap(overview.legend.first)
        XCTAssertEqual(entry.term, "Statusquelle eingeschränkt")
        XCTAssertEqual(
            entry.explanation,
            "Konfiguration unvollständig, Status kann fehlen.")
        for claim in ["kommen an", "kommt an", "empfängt", "Signale"] {
            XCTAssertFalse(entry.explanation.contains(claim), claim)
        }
    }

    /// Weiter applies the consent toggle, so "missing" only promises an entry
    /// when the user agreed to the integration.
    func testMissingExplanationFollowsTheConsent() throws {
        let missing = [ProviderIntegrationResult(provider: "codex", state: .missing)]
        let agreed = try XCTUnwrap(
            OnboardingToolsProjection.overview(
                accounts: [], integrations: missing, integrationConsent: true
            ).legend.first)
        XCTAssertEqual(agreed.explanation, "wird beim Weiter eingetragen.")
        let declined = try XCTUnwrap(
            OnboardingToolsProjection.overview(
                accounts: [], integrations: missing, integrationConsent: false
            ).legend.first)
        XCTAssertEqual(
            declined.explanation,
            "ohne Einbindung nicht eingetragen.")
        XCTAssertFalse(declined.explanation.contains("Weiter"))
    }
}
