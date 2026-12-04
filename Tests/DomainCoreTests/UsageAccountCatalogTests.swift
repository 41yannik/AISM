import XCTest
@testable import DomainCore

final class UsageAccountCatalogTests: XCTestCase {
    func testAccountsAppearInTheAgreedOrder() {
        XCTAssertEqual(
            UsageAccountCatalog.all.map(\.id),
            [
                "claude", "codex", "grok", "qwen", "deepseek", "kimi", "mistral",
                "mimo", "muse", "zai", "antigravity", "cursor", "opencode", "kilo", "openrouter",
            ])
        XCTAssertEqual(
            UsageAccountCatalog.all.filter { $0.group == .router }.map(\.id),
            ["opencode", "kilo", "openrouter"])
        XCTAssertNotNil(UsageAccountCatalog.descriptor(id: "cursor"))
        XCTAssertNotNil(UsageAccountCatalog.descriptor(id: "opencode"))
        XCTAssertNotNil(UsageAccountCatalog.descriptor(id: "antigravity"))
    }

    /// Owner decision 2026-11-25: Gemini is no usage account any more.
    func testUnsupportedClientsKeepTheirReason() {
        XCTAssertEqual(UsageAccountCatalog.unsupported.map(\.id), ["gemini"])
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "gemini"))
        for entry in UsageAccountCatalog.unsupported {
            XCTAssertNotNil(AIProviderCatalog.all.first { $0.id == entry.clientProviderID }, entry.id)
        }
    }

    func testEveryLinkedClientExistsInTheProviderCatalog() {
        for account in UsageAccountCatalog.all {
            guard let client = account.clientProviderID else { continue }
            XCTAssertNotNil(AIProviderCatalog.all.first { $0.id == client }, account.id)
            XCTAssertEqual(UsageAccountCatalog.account(forClientProvider: client)?.id, account.id)
        }
    }

    /// Only a documented, non-interactive logout earns an "Abmelden" button
    /// (task C, `--help` checked 2026-10-02): MiMo's has no `--provider`
    /// (a picker nobody can answer), OpenCode opens an account picker without a
    /// credential argument (`--help` checked 2026-11-25), Kilo documents none, API keys use
    /// "Entfernen".
    func testOnlyDocumentedNonInteractiveLogoutsAreInTheCatalog() {
        let withSignOut = UsageAccountCatalog.all.filter { $0.signOut != nil }
        XCTAssertEqual(withSignOut.map(\.id), ["claude", "codex", "grok", "muse", "cursor"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "claude")?.signOut, ["auth", "logout"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "codex")?.signOut, ["logout"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "grok")?.signOut, ["logout"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "muse")?.signOut, ["logout"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "cursor")?.signOut, ["logout"])
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "opencode")?.signOut)
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "mimo")?.signOut)
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "kilo")?.signOut)
    }

    /// ADR-021 amendment 2026-10-09 (A1): every account declares a sign-in
    /// capability and a key capability. One row per account, pinned against
    /// the provider-integrations guide of the same day.
    func testEveryAccountDeclaresItsTwoCapabilities() {
        typealias Row = (
            id: String, signIn: UsageAccountSignInCapability,
            key: UsageAccountKeyCapability, dedicatedKeyItem: Bool
        )
        let expected: [Row] = [
            (
                "claude",
                .backgroundCLI(
                    command: "claude", arguments: ["auth", "login"],
                    check: .claudeAuthStatus), .storedOnly, true
            ),
            (
                "codex", .backgroundCLI(command: "codex", arguments: ["login"], check: .codexLoginStatus),
                .handedToClient(command: "codex", arguments: ["login", "--with-api-key"]), true
            ),
            (
                "grok",
                .backgroundCLI(
                    command: "grok", arguments: ["login", "--oauth"],
                    check: .credentialFilePresent(relativePath: ".grok/auth.json")),
                .storedOnly, true
            ),
            ("qwen", .terminalCLI(command: "qwen", instruction: "/auth", check: nil), .storedOnly, false),
            (
                "deepseek", .apiKeyPage(URL(string: "https://platform.deepseek.com/api_keys")!, .keyPage),
                .verifiedBy(.deepSeekBalance), false
            ),
            (
                "kimi", .terminalCLI(command: "kimi", instruction: "/login", check: nil),
                .verifiedBy(.moonshotBalance), false
            ),
            (
                "mistral", .terminalCLI(command: "vibe", instruction: "vibe --setup", check: nil),
                .storedOnly, false
            ),
            (
                "mimo",
                .backgroundCLI(
                    command: "mimo",
                    arguments: ["providers", "login", "--provider", "xiaomi"],
                    check: .mimoWhoami), .storedOnly, true
            ),
            (
                "muse",
                .terminalCLI(
                    command: "muse", instruction: "muse login",
                    check: .credentialFilePresent(relativePath: ".config/muse/auth.json")),
                .storedOnly, true
            ),
            (
                "zai", .apiKeyPage(URL(string: "https://docs.z.ai/devpack/quick-start")!, .guide),
                .storedOnly, false
            ),
            (
                "antigravity",
                .terminalCLI(
                    command: "agy", instruction: "agy acp --login",
                    check: .antigravityModels),
                .storedOnly, true
            ),
            (
                "cursor",
                .backgroundCLI(
                    command: "cursor-agent", arguments: ["login"], check: .cursorAgentStatus),
                .storedOnly, true
            ),
            (
                "opencode",
                .terminalCLI(
                    command: "opencode", instruction: "opencode auth login",
                    check: .openCodeAuthList),
                .verifiedBy(.openCodeGoUsage), true
            ),
            (
                "kilo",
                .terminalCLI(
                    command: "kilo", instruction: "/connect",
                    check: .credentialFilePresent(relativePath: ".local/share/kilo/auth.json")),
                .storedOnly, true
            ),
            (
                "openrouter", .oauthPKCE,
                .verifiedBy(.openRouterKey), false
            ),
        ]
        XCTAssertEqual(UsageAccountCatalog.all.map(\.id), expected.map(\.id))
        for row in expected {
            let descriptor = UsageAccountCatalog.descriptor(id: row.id)
            XCTAssertEqual(descriptor?.signInCapability, row.signIn, row.id)
            XCTAssertEqual(descriptor?.keyCapability, row.key, row.id)
            XCTAssertEqual(descriptor?.usesDedicatedKeyItem, row.dedicatedKeyItem, row.id)
        }
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "muse")?.quotaSource, .museUsage)
        XCTAssertEqual(
            UsageAccountCatalog.descriptor(id: "antigravity")?.quotaSource, .antigravityStatusLine)
        XCTAssertEqual(
            UsageAccountCatalog.descriptor(id: "antigravity")?.terminalSignInCommand,
            ["agy", "acp", "--login"])
        XCTAssertEqual(
            UsageAccountCatalog.descriptor(id: "antigravity")?.clientProviderID, "antigravity")
    }

    /// Only OpenRouter signs in through the PKCE flow (ADR-021 amended
    /// decision 4); the balance source of a `verifiedBy` key is the row's
    /// quota source.
    func testOnlyOpenRouterUsesPKCEAndVerifiedKeysMatchTheQuotaSource() {
        XCTAssertEqual(
            UsageAccountCatalog.all.filter { $0.signInCapability == .oauthPKCE }.map(\.id), ["openrouter"])
        for descriptor in UsageAccountCatalog.all {
            if case .verifiedBy(let source) = descriptor.keyCapability {
                XCTAssertEqual(source, descriptor.quotaSource, descriptor.id)
            }
        }
    }

    /// Only Claude documents a second background login for API billing
    /// (`claude auth login --console`).
    func testOnlyClaudeHasAConsoleSignIn() {
        XCTAssertEqual(
            UsageAccountCatalog.descriptor(id: "claude")?.consoleSignInArguments,
            ["auth", "login", "--console"])
        for descriptor in UsageAccountCatalog.all where descriptor.id != "claude" {
            XCTAssertNil(descriptor.consoleSignInArguments, descriptor.id)
        }
    }

    /// The pre-P7 `signIn` and `signInCheck` are derived from the two
    /// capabilities so the controls built on them keep their behavior
    /// until P7b: a background login reads `providerCLI`, everything else
    /// `apiKey`; a sign-in without a check falls back to the stored key.
    func testTheLegacySignInRouteIsDerivedFromTheCapabilities() {
        let mimo = UsageAccountCatalog.descriptor(id: "mimo")
        XCTAssertEqual(
            mimo?.signIn,
            .providerCLI(
                command: "mimo", arguments: ["providers", "login", "--provider", "xiaomi"]))
        XCTAssertEqual(mimo?.signInCheck, .mimoWhoami)
        XCTAssertEqual(mimo?.checksCredentialFile, false)
        XCTAssertEqual(mimo?.quotaSource, UsageAccountQuotaSource.none)
        XCTAssertEqual(mimo?.clientProviderID, "mimo-code")

        let zai = UsageAccountCatalog.descriptor(id: "zai")
        XCTAssertEqual(zai?.signIn, .apiKey)
        XCTAssertEqual(zai?.signInCheck, .storedAPIKey)
        XCTAssertEqual(zai?.quotaSource, UsageAccountQuotaSource.none)
        XCTAssertEqual(zai?.clientProviderID, "glm")

        // Kilo's Terminal sign-in has no background login: its row keeps the
        // key controls and its credential-file check.
        let kilo = UsageAccountCatalog.descriptor(id: "kilo")
        XCTAssertEqual(kilo?.signIn, .apiKey)
        XCTAssertEqual(
            kilo?.signInCheck,
            .credentialFilePresent(relativePath: ".local/share/kilo/auth.json"))
        XCTAssertEqual(kilo?.checksCredentialFile, true)
    }

    /// Qwen Code signs in with `/auth` inside its TUI; its OAuth cache
    /// belongs to the free tier discontinued on 2026-04-15 (qwen-code
    /// docs/users/configuration/auth.md at bb213cd). The cache is named as
    /// an old login, never read, and the legacy check still derives.
    func testQwenSignsInInTheTerminalAndNamesItsOldOAuthCacheOnly() {
        let qwen = UsageAccountCatalog.descriptor(id: "qwen")
        XCTAssertEqual(qwen?.legacyCredentialFile, ".qwen/oauth_creds.json")
        XCTAssertEqual(qwen?.signIn, .apiKey)
        XCTAssertEqual(
            qwen?.signInCheck,
            .storedAPIKeyThenLegacyCredentialFile(relativePath: ".qwen/oauth_creds.json"))
        XCTAssertEqual(
            qwen?.checksCredentialFile, false,
            "the old cache is no login AISM checks after a sign-in")
        XCTAssertEqual(qwen?.quotaSource, UsageAccountQuotaSource.none)
        XCTAssertNil(qwen?.signOut)
        for descriptor in UsageAccountCatalog.all where descriptor.id != "qwen" {
            XCTAssertNil(descriptor.legacyCredentialFile, descriptor.id)
        }
    }

    /// An old login cache is neither connected nor verified; a sign-in that
    /// cannot be checked is not connected either.
    func testALegacyCredentialAndAnUncheckableSignInAreNotConnected() {
        XCTAssertFalse(AccountSignInState.legacyCredentialFound.isConnected)
        XCTAssertFalse(AccountSignInState.notCheckable.isConnected)
    }

    /// Claude sign-in must always complete in Claude Code itself.
    func testClaudeSignsInThroughClaudeCodeOnly() {
        let claude = UsageAccountCatalog.descriptor(id: "claude")
        XCTAssertEqual(claude?.signIn, .providerCLI(command: "claude", arguments: ["auth", "login"]))
        XCTAssertEqual(claude?.signInCheck, .claudeAuthStatus)
        XCTAssertEqual(claude?.signInCapability.command, "claude")
        XCTAssertEqual(claude?.signInCapability.runsInBackground, true)
    }

    /// ADR-021 amendment (P4): a second, opt-in method per account for
    /// organization-wide figures. Only the four documented admin or
    /// management endpoints; every other account has none.
    func testOrganizationSourcesAreTheFourDocumentedAdminEndpoints() {
        let withSource = UsageAccountCatalog.all.filter { $0.organizationSource != nil }
        XCTAssertEqual(withSource.map(\.id), ["claude", "codex", "grok", "cursor", "openrouter"])
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "claude")?.organizationSource, .anthropicCostReport)
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "codex")?.organizationSource, .openAICosts)
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "grok")?.organizationSource, .xaiPrepaidBalance)
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "cursor")?.organizationSource, .cursorTeamSpend)
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "openrouter")?.organizationSource, .openRouterCredits)
        XCTAssertEqual(
            Set(withSource.compactMap(\.organizationSource)),
            Set(UsageAccountOrganizationSource.allCases),
            "every documented endpoint belongs to exactly one account")
    }

    /// Only xAI's path carries a team id; the other sources need the key alone.
    func testOnlyXAINeedsATeamID() {
        XCTAssertTrue(UsageAccountOrganizationSource.xaiPrepaidBalance.needsTeamID)
        for source in [
            UsageAccountOrganizationSource.anthropicCostReport, .openAICosts, .openRouterCredits,
            .cursorTeamSpend,
        ] {
            XCTAssertFalse(source.needsTeamID, "\(source)")
        }
    }

    /// The organization method never counts as the account's sign-in: the
    /// catalog keeps the default method untouched on the same descriptor.
    func testOrganizationSourceLeavesTheDefaultMethodUntouched() {
        let claude = UsageAccountCatalog.descriptor(id: "claude")
        XCTAssertEqual(claude?.signIn, .providerCLI(command: "claude", arguments: ["auth", "login"]))
        XCTAssertEqual(claude?.quotaSource, .claudeStatusLine)
        let grok = UsageAccountCatalog.descriptor(id: "grok")
        XCTAssertEqual(grok?.quotaSource, UsageAccountQuotaSource.none)
        XCTAssertEqual(grok?.signInCheck, .credentialFilePresent(relativePath: ".grok/auth.json"))
    }

    func testMoneyRejectsNonCodes() {
        XCTAssertNil(AccountMoney(amount: 1, currency: "US"))
        XCTAssertNil(AccountMoney(amount: .nan, currency: "USD"))
        XCTAssertEqual(AccountMoney(amount: 1, currency: "usd")?.currency, "USD")
    }

    // MARK: Account instances (plan P8a)

    /// Only the clients whose config and status root an isolated check saw
    /// relocate on 2026-10-10 (B1) take further sign-in instances; token
    /// separation is claimed for none of them. Gemini, Kimi and Mistral
    /// document a variable but were not checked; Qwen has none.
    func testOnlyVerifiedRootVariablesAllowSignInInstances() {
        let capable = UsageAccountCatalog.all.filter { $0.rootVariable != nil }.map(\.id)
        XCTAssertEqual(capable, ["claude", "codex", "grok", "mimo"])
        XCTAssertNil(
            UsageAccountCatalog.descriptor(id: "muse")?.rootVariable,
            "muse has no sign-in root variable")
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "claude")?.rootVariable, "CLAUDE_CONFIG_DIR")
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "codex")?.rootVariable, "CODEX_HOME")
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "grok")?.rootVariable, "GROK_HOME")
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "mimo")?.rootVariable, "MIMOCODE_HOME")
        for id in capable {
            XCTAssertEqual(
                UsageAccountCatalog.descriptor(id: id)?.instanceSupport,
                .signInRoot(
                    variable: UsageAccountCatalog.descriptor(id: id)!.rootVariable!,
                    layout: .direct), id)
        }
        for id in ["kimi", "mistral", "kilo", "muse"] {
            let support = UsageAccountCatalog.descriptor(id: id)?.instanceSupport
            XCTAssertNil(support?.rootVariable, id)
            XCTAssertEqual(support?.allowsFurtherInstances, false, id)
        }
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "qwen")?.rootVariable)
    }

    /// Key-only accounts take further instances without a root: a second
    /// key is just a second Keychain item.
    func testKeyOnlyAccountsAllowFurtherKeyInstances() {
        let keyOnly = UsageAccountCatalog.all.filter { $0.instanceSupport == .keyOnly }.map(\.id)
        XCTAssertEqual(keyOnly, ["qwen", "deepseek", "zai", "openrouter"])
        for account in UsageAccountCatalog.all where account.instanceSupport == .keyOnly {
            XCTAssertNil(account.rootVariable, account.id)
            XCTAssertTrue(account.instanceSupport.allowsFurtherInstances, account.id)
        }
    }

    /// The keyless Claude Console sign-in belongs to instance 1 only: no
    /// isolated check proved that `CLAUDE_CONFIG_DIR` separates it.
    func testConsoleSignInStaysWithInstanceOne() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        XCTAssertEqual(
            claude.consoleSignInArguments(for: .first("claude")),
            ["auth", "login", "--console"])
        XCTAssertNil(claude.consoleSignInArguments(for: AccountInstanceID(provider: "claude", number: 2)!))
        XCTAssertNil(claude.consoleSignInArguments(for: .first("codex")))
    }

    /// The usage-mode key is the client provider id, never the account id
    /// (review F1): instance 1 keeps the key AISM has always written.
    func testUsageModeKeyIsTheClientProviderIdPlusInstance() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let codex = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "codex"))
        XCTAssertEqual(claude.usageModeProviderKey(for: .first("claude")), "claude-code")
        XCTAssertEqual(codex.usageModeProviderKey(for: .first("codex")), "codex")
        XCTAssertEqual(
            claude.usageModeProviderKey(for: AccountInstanceID(provider: "claude", number: 2)!),
            "claude-code@2")
        XCTAssertNil(claude.usageModeProviderKey(for: .first("codex")))
        XCTAssertEqual(
            UsageAccountCatalog.descriptor(id: "deepseek")?.usageModeProviderKey(for: .first("deepseek")),
            "deepseek")
        XCTAssertNil(UsageAccountCatalog.descriptor(id: "openrouter")?.usageModeProviderKey(for: .first("openrouter")))
        for account in UsageAccountCatalog.all {
            XCTAssertEqual(
                account.usageModeProviderKey(for: .first(account.id)),
                account.clientProviderID, account.id)
        }
    }
}
