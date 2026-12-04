import XCTest
@testable import DomainCore

/// Catalog-wide invariants of ADR-021: every entry of `UsageAccountCatalog`
/// ships complete and honest. A sign-in route states how AISM checks its
/// result or why it cannot be checked, a key states what is done with it,
/// every path is relative to the provider home, and a state AISM never
/// checked never counts as connected (core rule 1). A future provider row
/// fails these tests until every field is filled; the exhaustive switches
/// fail the build when the capability enums gain a case no test looks at.
final class UsageAccountCatalogInvariantTests: XCTestCase {
    /// Whether the balance client asks this quota source over the network.
    /// A key that is only stored or handed to a client is never sent
    /// (ADR-021 §4). The switch has no default, so a new source fails the
    /// build until it is classified here.
    private static func isNetworkQuotaSource(_ source: UsageAccountQuotaSource) -> Bool {
        switch source {
        case .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage: return true
        case .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage, .none: return false
        }
    }

    func testEveryEntryHasACompleteIdentity() {
        var seenIDs = Set<String>()
        var seenClients = Set<String>()
        for account in UsageAccountCatalog.all {
            let id = account.id.trimmingCharacters(in: .whitespaces)
            XCTAssertFalse(id.isEmpty, "a catalog entry needs an id")
            XCTAssertTrue(seenIDs.insert(account.id).inserted, "duplicate account id \(account.id)")
            // `@` and `#` separate instances and slots; neither may occur in
            // an id or a name could alias another account's item.
            XCTAssertFalse(account.id.contains("#"), account.id)
            XCTAssertFalse(account.id.contains("@"), account.id)
            XCTAssertNotNil(AccountInstanceID(provider: account.id, number: 1), account.id)
            XCTAssertFalse(
                account.displayName.trimmingCharacters(in: .whitespaces).isEmpty,
                "\(account.id): a catalog entry needs a display name")
            if let client = account.clientProviderID {
                XCTAssertFalse(client.isEmpty, account.id)
                XCTAssertTrue(
                    seenClients.insert(client).inserted,
                    "two accounts claim the client \(client)")
                XCTAssertNotNil(
                    AIProviderCatalog.all.first { $0.id == client },
                    "\(account.id): unknown client provider \(client)")
            }
        }
    }

    /// A background login only ever claims a result the client's own status
    /// command or credential file reported; the stored key of the account is
    /// no answer to "did the login work".
    func testABackgroundLoginIsCheckedByItsClientNeverByTheStoredKey() {
        for account in UsageAccountCatalog.all {
            guard case .backgroundCLI(let command, let arguments, let check) = account.signInCapability
            else { continue }
            XCTAssertFalse(command.isEmpty, account.id)
            XCTAssertFalse(arguments.isEmpty, "\(account.id): a login command needs arguments")
            switch check {
            case .claudeAuthStatus, .codexLoginStatus, .mimoWhoami, .cursorAgentStatus,
                .openCodeAuthList, .antigravityModels:
                break
            case .credentialFilePresent(let path):
                assertWellFormedCredentialPath(path, account: account.id)
            case .storedAPIKey, .storedAPIKeyThenLegacyCredentialFile:
                XCTFail("\(account.id): AISM's stored key is no check of the client's login")
            }
        }
    }

    /// A Terminal sign-in names the command and what to type in it. Its
    /// result is checked where a credential file is documented and reads
    /// "Anmeldung nicht prüfbar" otherwise, never a guess.
    func testATerminalLoginNamesItsInstructionAndEitherACheckOrNone() {
        for account in UsageAccountCatalog.all {
            guard case .terminalCLI(let command, let instruction, let check) = account.signInCapability
            else { continue }
            XCTAssertFalse(command.isEmpty, account.id)
            XCTAssertFalse(instruction.isEmpty, "\(account.id): the Terminal sign-in names no instruction")
            switch check {
            case nil, .claudeAuthStatus, .codexLoginStatus, .mimoWhoami, .cursorAgentStatus,
                .openCodeAuthList, .antigravityModels:
                break
            case .credentialFilePresent(let path):
                assertWellFormedCredentialPath(path, account: account.id)
            case .storedAPIKey, .storedAPIKeyThenLegacyCredentialFile:
                XCTFail("\(account.id): AISM's stored key is no check of the client's login")
            }
        }
    }

    /// Browser-first sign-in (owner decision 2026-10-23, ADR-021 amendment
    /// 2026-10-24): every catalog account has a sign-in action of exactly
    /// the route the audit assigned, (a) OAuth before (b) the provider's CLI
    /// before (c) the provider's key page, and every page a sign-in may open
    /// is https on a documented host. A new row fails here until it is
    /// placed; the old catalog failed because deepseek and zai had no action.
    func testEveryCatalogAccountHasABrowserFirstSignInRoute() {
        let expected: [String: UsageAccountSignInRoute] = [
            "claude": .providerCLI, "codex": .providerCLI, "grok": .providerCLI,
            "qwen": .providerCLI, "deepseek": .apiKeyPage, "kimi": .providerCLI,
            "mistral": .providerCLI, "mimo": .providerCLI,
            "muse": .providerCLI, "zai": .apiKeyPage, "antigravity": .providerCLI,
            "cursor": .providerCLI, "opencode": .providerCLI, "kilo": .providerCLI,
            "openrouter": .oauth,
        ]
        XCTAssertEqual(Set(expected.keys), Set(UsageAccountCatalog.all.map(\.id)))
        for account in UsageAccountCatalog.all {
            XCTAssertEqual(account.signInCapability.route, expected[account.id], account.id)
            switch account.signInCapability {
            case .backgroundCLI(let command, _, _), .terminalCLI(let command, _, _):
                XCTAssertFalse(command.isEmpty, account.id)
            case .oauthPKCE:
                XCTAssertTrue(
                    UsageAccountCatalog.isDocumentedSignInPage(UsageAccountCatalog.openRouterAuthorizationPage))
            case .apiKeyPage(let url, _):
                XCTAssertTrue(
                    UsageAccountCatalog.isDocumentedSignInPage(url),
                    "\(account.id): \(url) is not a documented sign-in page")
                XCTAssertNil(account.keyPage, "\(account.id): the route carries the page itself")
            }
            XCTAssertEqual(
                account.signInCapability.keyPageKind, Self.expectedKeyPageKind[account.id],
                "\(account.id): a guide must not pass as a key page")
            if let page = account.keyPageURL {
                XCTAssertEqual(page.scheme, "https", account.id)
                XCTAssertTrue(UsageAccountCatalog.isDocumentedSignInPage(page), "\(account.id): \(page)")
            }
        }
        XCTAssertFalse(UsageAccountCatalog.isDocumentedSignInPage(URL(string: "http://platform.deepseek.com/api_keys")!))
        XCTAssertFalse(UsageAccountCatalog.isDocumentedSignInPage(URL(string: "https://example.com/api_keys")!))
        XCTAssertFalse(UsageAccountCatalog.isDocumentedSignInPage(URL(string: "https://platform.deepseek.com.evil.test/")!))
        XCTAssertTrue(UsageAccountCatalog.isDocumentedSignInPage(URL(string: "https://PLATFORM.deepseek.com/api_keys")!))
    }

    /// DeepSeek's page is a verified key page; Z.ai's is a documented guide
    /// (matrix L17 names no key-page URL), and the old catalog called it a
    /// key page.
    private static let expectedKeyPageKind: [String: UsageAccountKeyPageKind] = [
        "deepseek": .keyPage, "zai": .guide,
    ]

    /// A Terminal route whose login is a command line names the whole
    /// command in the catalog: the first word is the program, the words
    /// are the instruction the sheet shows. `open -a Terminal` passes no
    /// arguments, so the old code started `muse` bare and left "login" as
    /// a caption; this pins which rows need the typed command.
    func testATerminalCommandLineRouteNamesTheWholeCommand() {
        let expected: [String: [String]] = [
            "muse": ["muse", "login"],
            "mistral": ["vibe", "--setup"],
            "antigravity": ["agy", "acp", "--login"],
            "opencode": ["opencode", "auth", "login"],
        ]
        for account in UsageAccountCatalog.all {
            let typed = account.terminalSignInCommand
            XCTAssertEqual(typed, expected[account.id] ?? [], account.id)
            guard !typed.isEmpty else { continue }
            guard case .terminalCLI(let command, let instruction, _) = account.signInCapability else {
                return XCTFail("\(account.id): only a Terminal route has a typed command")
            }
            XCTAssertEqual(typed.first, command, account.id)
            XCTAssertEqual(typed.joined(separator: " "), instruction, account.id)
            XCTAssertFalse(typed.contains { $0.contains(" ") }, "\(account.id): one word per argument")
        }
    }

    /// A `.oauthPKCE` row has a flow: only OpenRouter's is implemented
    /// (ADR-021 amended decision 4), so any other row would show a dead button.
    func testAnOAuthPKCERowHasAFlow() {
        for account in UsageAccountCatalog.all {
            if case .oauthPKCE = account.signInCapability {
                XCTAssertEqual(account.id, "openrouter", "\(account.id): no PKCE flow is implemented for this row")
            }
        }
    }

    /// Every key states what is done with it: verified by a documented
    /// endpoint that is the row's own quota source, handed to a documented
    /// client command, or stored and never sent.
    func testEveryKeyCapabilityStatesWhatIsDoneWithIt() {
        for account in UsageAccountCatalog.all {
            switch account.keyCapability {
            case .verifiedBy(let source):
                XCTAssertEqual(
                    source, account.quotaSource,
                    "\(account.id): a verified key answers on exactly this row's quota source")
                XCTAssertNotEqual(
                    source, .none,
                    "\(account.id): a verified key without a documented source invents a check")
            case .handedToClient(let command, let arguments):
                XCTAssertFalse(command.isEmpty, account.id)
                XCTAssertFalse(arguments.isEmpty, account.id)
                XCTAssertFalse(
                    Self.isNetworkQuotaSource(account.quotaSource),
                    "\(account.id): a handed-over key is not sent to a balance endpoint")
            case .storedOnly:
                XCTAssertFalse(
                    Self.isNetworkQuotaSource(account.quotaSource),
                    "\(account.id): a storedOnly key is never sent; its quota source must be local or none")
            }
        }
    }

    /// Credential files are read below the provider home; an absolute path
    /// or one escaping upwards would look at the wrong place or outside it.
    func testEveryCredentialFileIsARelativePathBelowTheProviderHome() {
        for account in UsageAccountCatalog.all {
            switch account.signInCapability {
            case .backgroundCLI(_, _, .credentialFilePresent(let path)),
                .terminalCLI(_, _, .credentialFilePresent(let path)):
                assertWellFormedCredentialPath(path, account: account.id)
            case .backgroundCLI, .terminalCLI, .apiKeyPage, .oauthPKCE:
                break
            }
            if let legacy = account.legacyCredentialFile {
                assertWellFormedCredentialPath(legacy, account: account.id)
            }
        }
    }

    /// "Abmelden" counts as done only when a check afterwards agrees
    /// (ADR-021 §1), so a row may offer it only with a checkable sign-in.
    func testAnAbmeldenButtonNeedsACheckableSignIn() {
        for account in UsageAccountCatalog.all where account.signOut != nil {
            XCTAssertFalse(account.signOut?.isEmpty ?? true, account.id)
            XCTAssertNotNil(
                account.signInCapability.check,
                "\(account.id): a logout without a sign-in check cannot confirm its result")
        }
    }

    /// A root variable is only claimed where an isolated check saw the
    /// client relocate (ADR-021 A2); an unsupported row names its reason
    /// instead of silently disabling further accounts.
    func testEveryInstanceSupportDeclaresItsEvidenceOrItsReason() {
        for account in UsageAccountCatalog.all {
            switch account.instanceSupport {
            case .signInRoot(let variable, _):
                XCTAssertNotNil(
                    account.signInCapability.command,
                    "\(account.id): a sign-in root belongs to a client command")
                XCTAssertNotNil(
                    variable.range(of: "^[A-Z][A-Z0-9_]*$", options: .regularExpression),
                    "\(account.id): \(variable) is no environment variable name")
            case .keyOnly:
                break
            case .unsupported(let reason):
                XCTAssertFalse(
                    reason.trimmingCharacters(in: .whitespaces).isEmpty,
                    "\(account.id): unsupported instance support names no reason")
            }
        }
    }

    /// The connectivity of every sign-in state, spelled out. A state AISM
    /// never checked (`unknown`, `checkFailed`, `notCheckable`,
    /// `keyInaccessible`) is never connected, and neither is a checked state
    /// that proves no current sign-in: `signedOut`, `clientMissing` (the
    /// provider's CLI is not installed) and `legacyCredentialFound` (only the
    /// credential file of a discontinued login exists). The exhaustive switch fails
    /// the build when the enum gains a case no one classified.
    func testAStateThatWasNeverCheckedIsNeverConnected() {
        func classified(_ state: AccountSignInState) -> Bool {
            switch state {
            case .signedIn, .credentialFound, .keyStored: return true
            case .unknown, .signedOut, .clientMissing, .checkFailed,
                .legacyCredentialFound, .keyInaccessible, .notCheckable:
                return false
            }
        }
        let everyCase: [AccountSignInState] = [
            .unknown, .signedOut, .signedIn(plan: nil), .signedIn(plan: "Max"),
            .credentialFound, .keyStored, .clientMissing, .checkFailed,
            .legacyCredentialFound, .keyInaccessible, .notCheckable,
        ]
        for state in everyCase {
            XCTAssertEqual(state.isConnected, classified(state), "\(state)")
        }
    }

    private func assertWellFormedCredentialPath(
        _ path: String, account: String, line: UInt = #line
    ) {
        XCTAssertFalse(path.isEmpty, "\(account): empty credential path", line: line)
        XCTAssertFalse(path.hasPrefix("/"), "\(account): \(path) is absolute", line: line)
        XCTAssertFalse(path.hasPrefix("~"), "\(account): \(path) is not expanded by AISM", line: line)
        XCTAssertFalse(path.contains(".."), "\(account): \(path) escapes the provider home", line: line)
        XCTAssertFalse(path.contains("//"), "\(account): \(path) has an empty component", line: line)
    }
}
