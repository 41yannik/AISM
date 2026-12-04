import XCTest
import DomainCore
import InstallerKit
@testable import AppCore

/// The provider page's grouping, built outside the view since 2026-10-01.
final class ProviderSettingsProjectionTests: XCTestCase {
    private func account(
        _ id: String, _ signIn: AccountSignInState,
        _ quota: AccountQuotaState = .notConnected
    ) -> AccountsModel.Account {
        AccountsModel.Account(
            descriptor: UsageAccountCatalog.descriptor(id: id)!, signIn: signIn, quota: quota)
    }

    /// Plan F9 (S-10): a signed-out row offers the key only where a key
    /// connects (a balance-verified key); a stored-only key connects nothing.
    func testTheSignedOutRowNamesTheMethodThatExists() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [
                account("zai", .signedOut), account("deepseek", .signedOut),
                account("openrouter", .signedOut), account("codex", .signedOut),
            ],
            integrations: [])
        func status(_ id: String) -> String? { rows.first { $0.id == id }?.statusText }
        XCTAssertEqual(status("zai"), "Nicht angemeldet")
        XCTAssertEqual(status("deepseek"), "Mit API-Schlüssel verbinden")
        XCTAssertEqual(status("openrouter"), "Mit API-Schlüssel verbinden")
        XCTAssertEqual(status("codex"), "Nicht angemeldet")
    }

    func testAccountsAreGroupedBySignInState() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [
                account("claude", .signedIn(plan: "Pro")),
                account("grok", .credentialFound),
                account("codex", .signedOut),
                account("kilo", .clientMissing),
                account("openrouter", .keyStored),
                account("deepseek", .signedOut),
            ],
            integrations: [])
        func group(_ id: String) -> ProviderSettingsRow.Group? { rows.first { $0.id == id }?.group }
        XCTAssertEqual(group("claude"), .signedIn)
        XCTAssertEqual(group("grok"), .signedIn)
        XCTAssertEqual(group("openrouter"), .signedIn)
        XCTAssertEqual(group("codex"), .available)
        XCTAssertEqual(group("deepseek"), .available)
        XCTAssertEqual(group("kilo"), .available)
    }

    /// Plan F8: a sign-in AISM cannot check, or whose check failed, is
    /// neither "Angemeldet" nor "Nicht angemeldet".
    func testAnUnverifiedSignInIsNotFiledAsSignedOut() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [account("qwen", .notCheckable), account("codex", .checkFailed)],
            integrations: [])
        for id in ["qwen", "codex"] {
            let title = rows.first { $0.id == id }?.group.title
            XCTAssertEqual(title, "Anmeldung unklar", id)
        }
    }

    /// Every catalog account stays directly visible in `.available` even when
    /// its CLI is not installed yet, while keeping its honest status text
    /// (owner decision 2026-11-25).
    func testAMissingTerminalClientWithoutACheckStaysAvailable() {
        let rows = ProviderSettingsProjection.rows(
            accounts: ["qwen", "kimi", "mistral", "antigravity", "claude"].map {
                account($0, .clientMissing)
            },
            integrations: [])
        func row(_ id: String) -> ProviderSettingsRow? { rows.first { $0.id == id } }
        for id in ["qwen", "kimi", "mistral", "antigravity", "claude"] {
            XCTAssertEqual(row(id)?.group, .available, id)
            XCTAssertEqual(row(id)?.statusText, "Programm nicht installiert", id)
        }
    }

    /// The four new clients carry the catalog display names, so the settings
    /// page, the guide and the matrix cannot drift apart. Dropped accounts
    /// (`gemini-cli`) stay omitted when no leftover key exists.
    func testNewClientsCarryTheirCatalogDisplayNames() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [],
            integrations: [ProviderIntegrationResult(provider: "gemini-cli", state: .configured)])
        func name(_ id: String) -> String? { rows.first { $0.id == id }?.name }
        XCTAssertNil(name("gemini-cli"), "dropped account without a leftover key is omitted")
        XCTAssertEqual(name("muse-code"), "Muse Code")
        XCTAssertEqual(name("cursor"), "Cursor")
        XCTAssertEqual(name("antigravity"), "Antigravity")
        let dropped = Set(UsageAccountCatalog.unsupported.map(\.clientProviderID))
        let expected = Set(AIProviderCatalog.all.map(\.id)).subtracting(dropped)
        XCTAssertEqual(
            Set(rows.map(\.id)), expected,
            "one row per active catalog client, without dropped accounts")
    }

    /// Plan F7: Cursor and Antigravity are now catalog accounts, so neither
    /// carries an unsupported caption.
    func testADroppedAccountNamesItsReasonAndItsLeftoverKey() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [], integrations: [], storedUnsupportedKeys: ["gemini"])
        XCTAssertNil(rows.first { $0.id == "cursor" }?.unsupportedText)
        XCTAssertNil(rows.first { $0.id == "antigravity" }?.unsupportedText)
        XCTAssertNil(rows.first { $0.id == "opencode" }?.unsupportedText)
        let gemini = rows.first { $0.id == "gemini-cli" }
        XCTAssertEqual(gemini?.unsupportedAccount?.id, "gemini")
        XCTAssertEqual(gemini?.hasStoredKey, true)
    }

    /// A found credential file is not a verified login (ADR-021 §2) and must
    /// not read like one.
    func testStatusTextKeepsVerifiedAndFoundApart() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [
                account("claude", .signedIn(plan: "Pro")),
                account("grok", .credentialFound),
                account("codex", .signedIn(plan: "ChatGPT")),
                account("mistral", .signedOut),
            ],
            integrations: [])
        func status(_ id: String) -> String? { rows.first { $0.id == id }?.statusText }
        XCTAssertEqual(status("claude"), "Angemeldet · Pro")
        XCTAssertEqual(status("grok"), "Angemeldet (lokal erkannt)")
        XCTAssertFalse(
            status("grok")?.contains("geprüft") ?? true,
            "a found file claims no check, neither verified nor failed")
        XCTAssertEqual(status("codex"), "Angemeldet über ChatGPT")
        // Plan F9: a stored-only key connects nothing.
        XCTAssertEqual(status("mistral"), "Nicht angemeldet")
    }

    /// A ChatGPT plan Codex reported reads like any plan; the sign-in mode
    /// keeps "über", for Codex only.
    func testCodexPlanReadsAsPlanAndAuthModeAsVia() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [
                account("codex", .signedIn(plan: "Pro")),
                account("claude", .signedIn(plan: "API-Schlüssel")),
            ],
            integrations: [])
        XCTAssertEqual(rows.first { $0.id == "codex" }?.statusText, "Angemeldet · Pro")
        XCTAssertEqual(rows.first { $0.id == "claude" }?.statusText, "Angemeldet · API-Schlüssel")
        let apiKey = ProviderSettingsProjection.rows(
            accounts: [account("codex", .signedIn(plan: "API-Schlüssel"))], integrations: [])
        XCTAssertEqual(apiKey.first?.statusText, "Angemeldet über API-Schlüssel")
    }

    /// Tools without an account appear once, observed or not installed.
    func testClientsWithoutAnAccountAreObservedOrNotInstalled() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [],
            integrations: [
                ProviderIntegrationResult(provider: "droid", state: .configured),
                ProviderIntegrationResult(provider: "cline", state: .notDetected),
            ])
        XCTAssertEqual(rows.first { $0.id == "droid" }?.group, .observedOnly)
        XCTAssertEqual(rows.first { $0.id == "droid" }?.statusText, "Statusquelle verbunden")
        XCTAssertEqual(rows.first { $0.id == "cline" }?.group, .notInstalled)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "no provider twice")
    }

    /// MiMo Code is installed and signed in: it belongs to its account row, not
    /// to "Weitere erkannte Tools" (the observed-only group), and not twice.
    func testMimoWithAnAccountIsNotListedAsObservedOnly() {
        let integrations = [ProviderIntegrationResult(provider: "mimo-code", state: .configured)]
        let withoutAccount = ProviderSettingsProjection.rows(accounts: [], integrations: integrations)
        XCTAssertEqual(
            withoutAccount.first { $0.id == "mimo-code" }?.group, .observedOnly,
            "the bug: no catalog account, so it was only observed")

        let rows = ProviderSettingsProjection.rows(
            accounts: [account("mimo", .signedIn(plan: nil))], integrations: integrations)
        XCTAssertEqual(rows.first { $0.id == "mimo" }?.group, .signedIn)
        XCTAssertEqual(rows.first { $0.id == "mimo" }?.statusText, "Angemeldet")
        XCTAssertNil(rows.first { $0.id == "mimo-code" }, "no second row for the same client")

        let signedOut = ProviderSettingsProjection.rows(
            accounts: [account("mimo", .signedOut)], integrations: integrations)
        XCTAssertEqual(
            signedOut.first { $0.id == "mimo" }?.group, .available,
            "offers Anmelden instead of leaving it unconnectable")
    }

    /// A present Muse credential file is the existing local sign-in copy.
    /// The client stays on that account row when the integration is installed.
    func testMuseCredentialFileUsesTheLocalSignInCopyAndNoSecondClientRow() {
        let integrations = [ProviderIntegrationResult(provider: "muse-code", state: .configured)]
        let withoutAccount = ProviderSettingsProjection.rows(accounts: [], integrations: integrations)
        XCTAssertEqual(withoutAccount.first { $0.id == "muse-code" }?.group, .observedOnly)

        let rows = ProviderSettingsProjection.rows(
            accounts: [account("muse", .credentialFound)], integrations: integrations)
        XCTAssertEqual(rows.first { $0.id == "muse" }?.group, .signedIn)
        XCTAssertEqual(rows.first { $0.id == "muse" }?.statusText, "Angemeldet (lokal erkannt)")
        XCTAssertEqual(
            rows.first { $0.id == "muse" }?.limitText,
            "Nutzungslimit in der Übersicht im Panel")
        XCTAssertNil(rows.first { $0.id == "muse-code" }, "no second row for the same client")

        let signedOut = ProviderSettingsProjection.rows(
            accounts: [account("muse", .signedOut)], integrations: integrations)
        XCTAssertEqual(signedOut.first { $0.id == "muse" }?.group, .available)
        XCTAssertNil(signedOut.first { $0.id == "muse-code" }, "no second row for the same client")
    }

    private static let balance = AccountQuotaState.current(
        .balance([AccountMoney(amount: 4.2, currency: "USD")!]),
        observedAt: Date(timeIntervalSince1970: 1_000))

    private static let everyQuota: [AccountQuotaState] = [
        .notConnected, .notProvided, .loading, balance, .noRecentValue,
        .unauthorized, .unavailable, .failed,
    ]

    private static func isCurrent(_ quota: AccountQuotaState) -> Bool {
        if case .current = quota { return true }
        return false
    }

    /// The check means "verified": the provider's own status command said
    /// so, or a documented balance endpoint accepted the stored key. A found
    /// credential file or an untested key never earns it (AGENTS.md rule 1).
    func testVerificationRuleForEverySignInAndQuotaCombination() {
        for quota in Self.everyQuota {
            let isCurrent = Self.isCurrent(quota)
            XCTAssertTrue(account("claude", .signedIn(plan: "Pro"), quota).isVerified, "\(quota)")
            XCTAssertTrue(account("mimo", .signedIn(plan: nil), quota).isVerified, "\(quota)")
            XCTAssertFalse(account("grok", .credentialFound, quota).isVerified, "\(quota)")
            XCTAssertEqual(account("deepseek", .keyStored, quota).isVerified, isCurrent, "\(quota)")
            XCTAssertEqual(account("openrouter", .keyStored, quota).isVerified, isCurrent, "\(quota)")
            XCTAssertEqual(account("kimi", .keyStored, quota).isVerified, isCurrent, "\(quota)")
            // Qwen and Mistral keys are stored, never sent: nothing verifies them.
            XCTAssertFalse(account("qwen", .keyStored, quota).isVerified, "\(quota)")
            XCTAssertFalse(account("mistral", .keyStored, quota).isVerified, "\(quota)")
            for signIn: AccountSignInState in [.unknown, .signedOut, .clientMissing, .checkFailed] {
                XCTAssertFalse(account("deepseek", signIn, quota).isVerified, "\(signIn) \(quota)")
                XCTAssertFalse(account("codex", signIn, quota).isVerified, "\(signIn) \(quota)")
            }
        }
    }

    /// A stored key reads by what its balance endpoint said; grouping stays
    /// by sign-in state.
    func testStoredKeyStatusTextFollowsTheBalanceAnswer() {
        func row(_ id: String, _ quota: AccountQuotaState) -> ProviderSettingsRow? {
            ProviderSettingsProjection.rows(
                accounts: [account(id, .keyStored, quota)], integrations: []
            ).first
        }
        for quota in Self.everyQuota {
            let expected: String
            switch quota {
            case .unauthorized: expected = "Schlüssel abgelehnt"
            case .current: expected = "Angemeldet · API-Schlüssel"
            default: expected = "API-Schlüssel gespeichert, nicht geprüft"
            }
            XCTAssertEqual(row("deepseek", quota)?.statusText, expected, "\(quota)")
            XCTAssertEqual(row("deepseek", quota)?.group, .signedIn, "\(quota)")
            XCTAssertEqual(
                row("qwen", quota)?.statusText, "API-Schlüssel gespeichert, nicht geprüft",
                "a key without a quota source is never verified: \(quota)")
        }
    }

    /// Qwen's OAuth cache from the discontinued free tier is not a sign-in:
    /// the row stays under "Nicht angemeldet", says what was found, and
    /// never earns the check, whatever the quota says.
    func testALegacyQwenLoginIsNamedButNeverReadsAsSignedIn() {
        for quota in Self.everyQuota {
            let account = account("qwen", .legacyCredentialFound, quota)
            XCTAssertFalse(account.isVerified, "\(quota)")
            let row = ProviderSettingsProjection.rows(accounts: [account], integrations: []).first
            XCTAssertEqual(row?.group, .available, "\(quota)")
            XCTAssertEqual(row?.statusText, "Alte Qwen-OAuth-Anmeldung erkannt", "\(quota)")
        }
    }

    /// The organization method (ADR-021 amendment 2026-10-08) adds a second
    /// line under the default method's status and never changes that status
    /// or the green check.
    func testOrganizationTextIsASecondLineThatLeavesTheDefaultMethodAlone() {
        func row(_ organization: AccountOrganizationState?) -> ProviderSettingsRow? {
            var account = account("claude", .signedIn(plan: "Max"))
            account.organization = organization
            return ProviderSettingsProjection.rows(accounts: [account], integrations: []).first
        }
        let reading = AccountQuotaReading.organizationSpend(
            amount: AccountMoney(amount: 1, currency: "USD")!, from: Date(), to: Date())
        let cases: [(AccountOrganizationState?, String?)] = [
            (nil, nil),
            (.loading, "Organisation: Admin-Schlüssel wird geprüft …"),
            (.current(reading, observedAt: Date()), "Organisation: Admin-Schlüssel geprüft"),
            (.unauthorized, "Organisation: Admin-Schlüssel abgelehnt"),
            (.forbidden, "Organisation: Schlüssel ohne Berechtigung"),
            (.failed, "Organisation: Abruf fehlgeschlagen"),
        ]
        for (state, expected) in cases {
            XCTAssertEqual(row(state)?.organizationText, expected, "\(String(describing: state))")
            XCTAssertEqual(row(state)?.statusText, "Angemeldet · Max", "\(String(describing: state))")
            XCTAssertEqual(row(state)?.account?.isVerified, true, "\(String(describing: state))")
            XCTAssertEqual(row(state)?.group, .signedIn, "\(String(describing: state))")
        }
    }

    func testLimitTextSaysWhetherTheProviderReportsALimit() {
        let rows = ProviderSettingsProjection.rows(
            accounts: [account("claude", .signedIn(plan: nil)), account("grok", .credentialFound)],
            integrations: [])
        XCTAssertEqual(
            rows.first { $0.id == "claude" }?.limitText,
            "Nutzungslimit in der Übersicht im Panel")
        XCTAssertEqual(
            rows.first { $0.id == "grok" }?.limitText,
            "Der Anbieter stellt kein Nutzungslimit bereit")
    }

    // MARK: Account instances (plan P8a)

    /// Every account the model builds is instance 1, so the row ids (which
    /// the control ids and the inventory tests derive from) are the bare
    /// catalog ids, byte for byte as before P8.
    func testInstanceOneRowsKeepTheBareCatalogIds() {
        let accounts = UsageAccountCatalog.all.map {
            AccountsModel.Account(descriptor: $0, cliSignIn: .unknown, key: .none, quota: .notConnected)
        }
        XCTAssertEqual(accounts.map(\.instance), UsageAccountCatalog.all.map { .first($0.id) })
        XCTAssertEqual(accounts.map(\.id), UsageAccountCatalog.all.map(\.id))
        let rows = ProviderSettingsProjection.rows(accounts: accounts, integrations: [])
        XCTAssertEqual(Array(rows.prefix(accounts.count)).map(\.id), UsageAccountCatalog.all.map(\.id))
    }

    /// A further instance keeps its descriptor and gets its own row id,
    /// so its controls and id-keyed state never collide with instance 1.
    func testFurtherInstancesGetTheirOwnRowId() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let second = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let accounts = [
            AccountsModel.Account(descriptor: claude, signIn: .signedIn(plan: "Pro"), quota: .notConnected),
            AccountsModel.Account(
                descriptor: claude, signIn: .signedOut, quota: .notConnected,
                instance: second),
        ]
        XCTAssertEqual(accounts.map(\.id), ["claude", "claude@2"])
        XCTAssertEqual(accounts[1].descriptor.id, "claude")
        let rows = ProviderSettingsProjection.rows(accounts: accounts, integrations: [])
        XCTAssertEqual(rows.prefix(2).map(\.id), ["claude", "claude@2"])
        XCTAssertEqual(rows.prefix(2).map(\.name), [rows[0].name, rows[0].name])
        XCTAssertEqual(rows[1].account?.instance, second)
        XCTAssertEqual(rows[0].group, .signedIn)
        XCTAssertEqual(rows[1].group, .available)
    }

    /// P7b: an inaccessible API key stays visible on its own line even when the
    /// CLI sign-in is connected.
    func testP7bInaccessibleKeyBesideConnectedCLISignInExposesKeyAccessText() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let connectedWithBlockedKey = AccountsModel.Account(
            descriptor: claude, cliSignIn: .signedIn(plan: "Pro"), key: .inaccessible,
            quota: .notConnected)
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(accounts: [connectedWithBlockedKey], integrations: []).first)
        XCTAssertEqual(row.statusText, "Angemeldet · Pro")
        XCTAssertEqual(row.keyAccessText, "API-Schlüssel: Zugriff nicht erlaubt")
        XCTAssertTrue(connectedWithBlockedKey.hasInaccessibleSecret)
    }

    /// P7b: a stored-only or un-handed-over key beside a signed-out CLI is
    /// grouped as `.unverified` and never reads as signed in.
    func testP7bStoredKeyBesideSignedOutCLIStaysUnverified() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let codex = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "codex"))
        let rows = ProviderSettingsProjection.rows(
            accounts: [
                AccountsModel.Account(
                    descriptor: claude, cliSignIn: .signedOut, key: .stored, quota: .notConnected),
                AccountsModel.Account(
                    descriptor: codex, cliSignIn: .signedOut, key: .stored, quota: .notConnected),
            ],
            integrations: [])
        for id in ["claude", "codex"] {
            let row = try XCTUnwrap(rows.first { $0.id == id })
            XCTAssertEqual(row.group, .unverified, id)
            XCTAssertEqual(row.statusText, "API-Schlüssel gespeichert, nicht geprüft", id)
        }
    }

    /// P8b: a labelled further instance shows `"Provider · Label"`.
    func testFurtherInstanceWithLabelDisplaysProviderDotLabel() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let second = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let account = AccountsModel.Account(
            descriptor: claude, cliSignIn: .signedOut, key: .none, quota: .notConnected,
            instance: second, label: "Arbeit", rootPath: "/tmp/claude-arbeit")
        let row = try XCTUnwrap(
            ProviderSettingsProjection.rows(accounts: [account], integrations: []).first)
        XCTAssertEqual(row.name, "Claude Code · Arbeit")
    }
}
