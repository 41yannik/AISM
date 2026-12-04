import Foundation

/// The one sign-in route the settings offered before P7 (ADR-021 amendment
/// 2026-10-09). Still derived from the two capabilities below so the
/// controls that were built on it keep working until P7b replaces them:
/// `providerCLI` for a background login, `apiKey` for everything else.
public enum UsageAccountSignIn: Equatable, Sendable {
    /// The provider's CLI signs in. `command` is the executable name,
    /// `arguments` the documented login subcommand.
    case providerCLI(command: String, arguments: [String])
    /// The user enters an API key, which only the Keychain stores.
    case apiKey
}

/// How AISM learns whether the account is signed in.
public enum UsageAccountSignInCheck: Equatable, Sendable {
    /// `claude auth status` (JSON, exit 0 when signed in).
    case claudeAuthStatus
    /// `codex login status` (exit 0 and "Logged in").
    case codexLoginStatus
    /// `mimo providers whoami --pure`: MiMo's own documented status command.
    /// It looks up the `xiaomi` entry of MiMo's local credential store (no
    /// network); only "signed in" or "not logged in" is kept, never the user
    /// id it prints.
    case mimoWhoami
    /// `cursor-agent status`: Cursor's documented CLI sign-in check; only
    /// "signed in" or "not logged in" is kept, never e-mail or user identity.
    case cursorAgentStatus
    /// `opencode auth list`: OpenCode's documented credential list; only
    /// whether at least one provider is signed in is kept, never tokens or IDs.
    case openCodeAuthList
    /// `agy models`: exits 0 only with a working Antigravity sign-in and,
    /// unlike `agy -p`, never opens the browser (checked 2026-11-25, 1.5.17).
    case antigravityModels
    /// A credential file the client writes. Its presence is reported as
    /// "Angemeldet (lokal erkannt)", never as a verified login; it is never read.
    case credentialFilePresent(relativePath: String)
    /// An API key exists in AISM's Keychain item. Only produced by the
    /// derived `signInCheck` of an account without a checkable sign-in;
    /// the key method itself lives in `keyCapability`.
    case storedAPIKey
    /// A stored AISM key first, exactly like `storedAPIKey`. Only without
    /// one: whether the client's credential file of a discontinued login
    /// still exists. That file is reported as an old login, never as a
    /// sign-in, and is never read. Derived from `legacyCredentialFile`.
    case storedAPIKeyThenLegacyCredentialFile(relativePath: String)
}

/// The sign-in method of an account (ADR-021 amendment 2026-10-09, A1).
/// AISM never runs a login flow of its own: the provider's client signs in,
/// visibly or in the background, or the provider documents none.
public enum UsageAccountSignInCapability: Equatable, Sendable {
    /// The provider's documented login command runs in a hidden
    /// pseudo-terminal; `check` is how AISM learns the result.
    case backgroundCLI(command: String, arguments: [String], check: UsageAccountSignInCheck)
    /// The client signs in only inside its own TUI: a visible Terminal runs
    /// `command` in the account's root and the user types `instruction`
    /// (P7b opens that window). Without a `check` the result reads
    /// "Anmeldung nicht prüfbar".
    case terminalCLI(command: String, instruction: String, check: UsageAccountSignInCheck?)
    /// A documented OAuth PKCE flow of the provider that yields a key
    /// (OpenRouter). Only the openrouter row uses it; the flow lives in
    /// `AccountsModel.signInWithBrowser` (ADR-021 amendment 2026-10-20).
    case oauthPKCE
    /// The provider documents neither a CLI nor an OAuth sign-in for third
    /// parties: "Anmelden" opens the provider's official API-key page in the
    /// browser and the user pastes the key (ADR-021 amendment 2026-10-24,
    /// route c). The page is only opened, never requested; its host must be
    /// in `UsageAccountCatalog.signInPageHosts`. The kind says whether the
    /// page is a verified key page or a documented guide that names where
    /// the key is created (Z.ai, matrix L17 verifies no key-page URL).
    case apiKeyPage(URL, UsageAccountKeyPageKind)

    /// The executable of a CLI sign-in, nil when there is none.
    public var command: String? {
        switch self {
        case .backgroundCLI(let command, _, _), .terminalCLI(let command, _, _): return command
        case .oauthPKCE, .apiKeyPage: return nil
        }
    }

    /// How the sign-in is checked, nil when it cannot be.
    public var check: UsageAccountSignInCheck? {
        switch self {
        case .backgroundCLI(_, _, let check): return check
        case .terminalCLI(_, _, let check): return check
        case .oauthPKCE, .apiKeyPage: return nil
        }
    }

    /// The browser-first route of this sign-in (ADR-021 amendment
    /// 2026-10-24): (a) a documented OAuth flow, (b) the provider's own
    /// CLI, (c) the provider's official API-key page.
    public var route: UsageAccountSignInRoute {
        switch self {
        case .oauthPKCE: return .oauth
        case .backgroundCLI, .terminalCLI: return .providerCLI
        case .apiKeyPage: return .apiKeyPage
        }
    }

    /// True for a login AISM runs itself in the background.
    public var runsInBackground: Bool {
        if case .backgroundCLI = self { return true }
        return false
    }

    /// The key-page route's page kind, nil for every other route.
    public var keyPageKind: UsageAccountKeyPageKind? {
        if case .apiKeyPage(_, let kind) = self { return kind }
        return nil
    }
}

/// What the key-page route opens (ADR-021 amendment 2026-10-24, route c).
public enum UsageAccountKeyPageKind: Equatable, Sendable {
    /// The provider's page where the key is created.
    case keyPage
    /// No key page is verified: the provider's documented guide that names
    /// where the key is created opens instead, and the UI says so.
    case guide
}

/// The order of preference of the browser-first sign-in (owner decision
/// 2026-10-23): every catalog account takes exactly one of these and never
/// shows a dead "Anmelden".
public enum UsageAccountSignInRoute: Equatable, Sendable, CaseIterable {
    /// (a) A documented OAuth or PKCE flow of the provider.
    case oauth
    /// (b) The provider's own CLI signs in, in the background or in Terminal.
    case providerCLI
    /// (c) The provider's official API-key page opens; the key is pasted.
    case apiKeyPage
}

/// What happens with an API key the user enters (ADR-021 amendment
/// 2026-10-09, A1). Every account takes a key; only these three things may
/// be done with it.
public enum UsageAccountKeyCapability: Equatable, Sendable {
    /// A documented endpoint answers for the key: the balance source.
    case verifiedBy(UsageAccountQuotaSource)
    /// A documented client command takes the key on stdin (never in
    /// arguments, environment or logs), after an explicit confirmation.
    case handedToClient(command: String, arguments: [String])
    /// The key is kept in the Keychain and not sent. It reads "gespeichert,
    /// nicht geprüft", never counts as verified and never as a payer.
    case storedOnly
}

/// Where the displayed limit comes from. Only provider-documented sources.
public enum UsageAccountQuotaSource: Equatable, Sendable {
    /// Claude Code's own `get_usage` answer (5 h and 7 d windows), else the
    /// status-line snapshot. The name is kept from the status-line-only days.
    case claudeStatusLine
    /// Codex's own `account/rateLimits/read` answer through `codex
    /// app-server`, else `rate_limits` from the newest live rollout or
    /// Codex's session logs. The name is kept from the rollout-only days.
    case codexRollout
    /// Antigravity CLI's own `/usage` answer, else its local status-line
    /// snapshot. The name is kept from the status-line-only days.
    case antigravityStatusLine
    /// Meta Muse's own `muse usage --json` answer. Local subprocess only.
    case museUsage
    /// `GET https://openrouter.ai/api/v1/key`
    case openRouterKey
    /// `GET https://api.deepseek.com/user/balance`
    case deepSeekBalance
    /// `GET https://api.moonshot.ai/v1/users/me/balance`
    case moonshotBalance
    /// `GET https://opencode.ai/inference/go/v1/usage` (OpenCode Go plan)
    case openCodeGoUsage
    /// The provider documents no source AISM may use.
    case none
}

/// A second, opt-in method per account that reads organization-wide
/// figures with an admin or management key (ADR-021 amendment, P4). It
/// never replaces the default method and never counts as the sign-in.
public enum UsageAccountOrganizationSource: Equatable, Sendable, CaseIterable {
    /// `GET https://api.anthropic.com/v1/organizations/cost_report`
    case anthropicCostReport
    /// `GET https://api.openai.com/v1/organization/costs`
    case openAICosts
    /// `GET https://openrouter.ai/api/v1/credits`
    case openRouterCredits
    /// `GET https://management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance`
    case xaiPrepaidBalance
    /// `POST https://api.cursor.com/teams/spend` (HTTP Basic Auth with Team API key)
    case cursorTeamSpend

    /// The request path carries a team id the user enters by hand.
    public var needsTeamID: Bool { self == .xaiPrepaidBalance }
}

/// One row of the usage overview and of the settings sign-in list.
public struct UsageAccountDescriptor: Equatable, Identifiable, Sendable {
    public enum Group: Equatable, Sendable {
        case provider
        case router
    }

    public let id: String
    public let displayName: String
    public let group: Group
    /// The `AIProviderCatalog` client this account belongs to, when there is
    /// one. Routers have none.
    public let clientProviderID: String?
    /// The sign-in method (ADR-021 A1).
    public let signInCapability: UsageAccountSignInCapability
    /// The key method (ADR-021 A1).
    public let keyCapability: UsageAccountKeyCapability
    public let quotaSource: UsageAccountQuotaSource
    /// The provider CLI's own non-interactive logout subcommand, only when
    /// its `--help` documents one that needs no picker. Nil: no "Abmelden"
    /// button (MiMo's logout has no `--provider`, Kilo documents none).
    public let signOut: [String]?
    /// The documented organization endpoint an admin or management key
    /// may read, nil for every account without one.
    public let organizationSource: UsageAccountOrganizationSource?
    /// The credential file of a login the provider has discontinued
    /// (Qwen OAuth). Named as an old login when no key is stored, never
    /// read, never counted as a sign-in.
    public let legacyCredentialFile: String?
    /// A second background login of the same client that signs in for API
    /// billing instead of a subscription (`claude auth login --console`).
    /// Nil for every other account. The button is P7b.
    public let consoleSignInArguments: [String]?
    /// Whether further accounts of this provider exist and how (ADR-021
    /// A2, plan P8). Sign-in instances only where an isolated check proved
    /// the client's root variable (B1, 2026-10-10).
    public let instanceSupport: UsageAccountInstanceSupport
    /// The provider's page where the user creates an API key, for a row
    /// whose sign-in is a CLI or OAuth flow (the key method's link). An
    /// `apiKeyPage` row carries its page in the capability instead. Nil
    /// where no single page is verified (Qwen).
    public let keyPage: URL?
    /// A Terminal route whose login is a documented command line rather
    /// than something typed inside the running TUI (`muse login`,
    /// `vibe --setup`). `open -a Terminal` runs a file without arguments,
    /// so AISM opens a Terminal window and shows this command to type;
    /// empty where the TUI itself takes the instruction (`/auth`).
    public let terminalSignInCommand: [String]

    public init(
        id: String,
        displayName: String,
        group: Group,
        clientProviderID: String?,
        signInCapability: UsageAccountSignInCapability,
        keyCapability: UsageAccountKeyCapability,
        quotaSource: UsageAccountQuotaSource,
        signOut: [String]? = nil,
        organizationSource: UsageAccountOrganizationSource? = nil,
        legacyCredentialFile: String? = nil,
        consoleSignInArguments: [String]? = nil,
        instanceSupport: UsageAccountInstanceSupport = .unsupported(
            reason: "Weitere Konten sind für diesen Anbieter nicht geprüft."),
        keyPage: URL? = nil,
        terminalSignInCommand: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.group = group
        self.clientProviderID = clientProviderID
        self.signInCapability = signInCapability
        self.keyCapability = keyCapability
        self.quotaSource = quotaSource
        self.signOut = signOut
        self.organizationSource = organizationSource
        self.legacyCredentialFile = legacyCredentialFile
        self.consoleSignInArguments = consoleSignInArguments
        self.instanceSupport = instanceSupport
        self.keyPage = keyPage
        self.terminalSignInCommand = terminalSignInCommand
    }

    /// The page where this account's key is created: the `apiKeyPage`
    /// route's own page, else `keyPage`. Opened in the browser only.
    public var keyPageURL: URL? {
        if case .apiKeyPage(let url, _) = signInCapability { return url }
        return keyPage
    }

    /// The console (API billing) sign-in of this instance: instance 1 only.
    /// Claude's docs do not separate keyless Console sign-ins per
    /// `CLAUDE_CONFIG_DIR`, and no isolated check proved it, so a further
    /// instance never offers it (plan P8 "Stop").
    public func consoleSignInArguments(for instance: AccountInstanceID) -> [String]? {
        guard instance.provider == id, instance.isFirst else { return nil }
        return consoleSignInArguments
    }

    /// The root variable a further sign-in instance passes to the client,
    /// nil for every other account.
    public var rootVariable: String? { instanceSupport.rootVariable }

    /// The provider key of the hover-card usage mode of one instance of
    /// this account (`usageAccountMode.<key>`). The key has always been the
    /// CLIENT provider id ("claude-code", not "claude"), so it is derived
    /// here from the descriptor and never from a bare instance name:
    /// instance 1 gives the existing key, instance n appends `@<n>`. Nil for
    /// an account without a client (no hover card, no mode) and for an
    /// instance of another account.
    public func usageModeProviderKey(for instance: AccountInstanceID) -> String? {
        guard instance.provider == id, let client = clientProviderID else { return nil }
        return instance.isFirst ? client : "\(client)@\(instance.number)"
    }

    /// The pre-P7 sign-in route, derived: the controls built on it (settings
    /// section, focus policy, control ids) keep their behavior until P7b.
    public var signIn: UsageAccountSignIn {
        if case .backgroundCLI(let command, let arguments, _) = signInCapability {
            return .providerCLI(command: command, arguments: arguments)
        }
        return .apiKey
    }

    /// The pre-P7 check, derived: the sign-in's own check when there is
    /// one, else the stored key (with Qwen's old login named after it).
    public var signInCheck: UsageAccountSignInCheck {
        if let check = signInCapability.check { return check }
        if let legacyCredentialFile {
            return .storedAPIKeyThenLegacyCredentialFile(relativePath: legacyCredentialFile)
        }
        return .storedAPIKey
    }

    /// Whether the key lives in its own Keychain item (`<id>#key`) next to
    /// a checkable sign-in, or in the bare item an account without one has
    /// used since before P7 (ADR-021 §3 after the 2026-10-09 amendment).
    public var usesDedicatedKeyItem: Bool {
        signInCapability.check != nil
    }
}

/// A client AISM keeps no usage account for (plan F7). `reason` is shown in
/// the settings row.
public struct UnsupportedUsageAccount: Equatable, Sendable {
    public let id: String
    public let clientProviderID: String
    public let reason: String

    public init(id: String, clientProviderID: String, reason: String) {
        self.id = id
        self.clientProviderID = clientProviderID
        self.reason = reason
    }
}

/// Accounts in the order the overview and the settings show them: model
/// providers first, then routers and platforms.
public enum UsageAccountCatalog {
    public static let all: [UsageAccountDescriptor] = [
        UsageAccountDescriptor(
            id: "claude", displayName: "Claude", group: .provider,
            clientProviderID: "claude-code",
            signInCapability: .backgroundCLI(
                command: "claude", arguments: ["auth", "login"], check: .claudeAuthStatus),
            // `ANTHROPIC_API_KEY` and `apiKeyHelper` are the client's own;
            // AISM hands nothing over.
            keyCapability: .storedOnly,
            quotaSource: .claudeStatusLine,
            signOut: ["auth", "logout"],
            organizationSource: .anthropicCostReport,
            consoleSignInArguments: ["auth", "login", "--console"],
            // Verified 2.1.287, 2026-10-10 (B1): `claude auth status` reports
            // `configDirectory` inside the variable's directory and writes
            // nothing to `~/.claude`. Whether the OAuth Keychain item is
            // separated per directory is not verified (P8b entry condition).
            instanceSupport: .signInRoot(variable: "CLAUDE_CONFIG_DIR", layout: .direct)),
        UsageAccountDescriptor(
            id: "codex", displayName: "Codex", group: .provider,
            clientProviderID: "codex",
            signInCapability: .backgroundCLI(
                command: "codex", arguments: ["login"], check: .codexLoginStatus),
            // The key goes to Codex on stdin and replaces the ChatGPT sign-in
            // of that root, only after an explicit confirmation.
            keyCapability: .handedToClient(command: "codex", arguments: ["login", "--with-api-key"]),
            quotaSource: .codexRollout,
            signOut: ["logout"],
            organizationSource: .openAICosts,
            // Verified 0.160.0, 2026-10-10 (B1): `codex login status` answers
            // inside the variable's directory, which must exist first, and
            // writes nothing to `~/.codex`. `auth.json` under that directory
            // is documented, not verified; whether Codex's keyring store
            // (cli_auth_credentials_store = keyring/auto) is separated by
            // CODEX_HOME is unverified (P8b entry condition).
            instanceSupport: .signInRoot(variable: "CODEX_HOME", layout: .direct)),
        UsageAccountDescriptor(
            id: "grok", displayName: "Grok", group: .provider,
            clientProviderID: "grok",
            signInCapability: .backgroundCLI(
                // Without the flag `grok login --help` (1.0.92) describes a
                // device code, which the hidden terminal would discard.
                command: "grok", arguments: ["login", "--oauth"],
                check: .credentialFilePresent(relativePath: ".grok/auth.json")),
            keyCapability: .storedOnly,
            quotaSource: .none,
            signOut: ["logout"],
            organizationSource: .xaiPrepaidBalance,
            // Verified 1.0.50, 2026-10-10 (B1): the client writes below
            // `$GROK_HOME` instead of `~/.grok`. `$GROK_HOME/auth.json` as its
            // credential file is documented, not verified; the per-root path
            // resolution is P8b.
            instanceSupport: .signInRoot(variable: "GROK_HOME", layout: .direct)),
        UsageAccountDescriptor(
            id: "qwen", displayName: "Qwen", group: .provider,
            clientProviderID: "qwen-code",
            // Qwen Code signs in with `/auth` inside its TUI (`qwen auth` is
            // removed) and keeps keys in `~/.qwen/settings.json` or env,
            // which AISM does not read. `~/.qwen/oauth_creds.json` is the
            // cache of Qwen OAuth, whose free tier was discontinued on
            // 2026-04-15 (qwen-code docs/users/configuration/auth.md at
            // bb213cd): only its existence is checked, as an old login.
            signInCapability: .terminalCLI(command: "qwen", instruction: "/auth", check: nil),
            keyCapability: .storedOnly,
            quotaSource: .none,
            legacyCredentialFile: ".qwen/oauth_creds.json",
            // Qwen Code has no root variable (ADR-021 A2).
            instanceSupport: .keyOnly),
        UsageAccountDescriptor(
            id: "deepseek", displayName: "DeepSeek", group: .provider,
            clientProviderID: "deepseek",
            // DeepSeek has no client and no sign-in for third parties (matrix
            // L13, VD): route (c). The key page was checked reachable on
            // 2026-10-01; the matrix verifies no key-page URL (gap recorded
            // in provider-integrations.md).
            signInCapability: .apiKeyPage(URL(string: "https://platform.deepseek.com/api_keys")!, .keyPage),
            keyCapability: .verifiedBy(.deepSeekBalance),
            quotaSource: .deepSeekBalance,
            instanceSupport: .keyOnly),
        UsageAccountDescriptor(
            id: "kimi", displayName: "Kimi", group: .provider,
            clientProviderID: "kimi-code",
            signInCapability: .terminalCLI(command: "kimi", instruction: "/login", check: nil),
            // A platform key answers on the balance endpoint; a Kimi Code
            // OAuth sign-in has no key.
            keyCapability: .verifiedBy(.moonshotBalance),
            quotaSource: .moonshotBalance,
            instanceSupport: .unsupported(
                reason: "KIMI_CODE_HOME ist dokumentiert, aber nicht in einer isolierten Umgebung geprüft."),
            keyPage: URL(string: "https://platform.kimi.ai/console/api-keys")!),
        UsageAccountDescriptor(
            id: "mistral", displayName: "Mistral", group: .provider,
            clientProviderID: "mistral-vibe",
            signInCapability: .terminalCLI(command: "vibe", instruction: "vibe --setup", check: nil),
            keyCapability: .storedOnly,
            quotaSource: .none,
            instanceSupport: .unsupported(
                reason: "VIBE_HOME ist dokumentiert, aber nicht in einer isolierten Umgebung geprüft."),
            keyPage: URL(string: "https://console.mistral.ai/api-keys")!,
            terminalSignInCommand: ["vibe", "--setup"]),
        UsageAccountDescriptor(
            id: "mimo", displayName: "Xiaomi MiMo", group: .provider,
            clientProviderID: "mimo-code",
            // `--provider` skips MiMo's provider picker, which nobody could
            // answer in the hidden login terminal; `xiaomi` is the id MiMo
            // logs for its own platform sign-in (not verified against a
            // signed-in outcome, provider-integrations guide).
            signInCapability: .backgroundCLI(
                command: "mimo", arguments: ["providers", "login", "--provider", "xiaomi"],
                check: .mimoWhoami),
            keyCapability: .storedOnly,
            quotaSource: .none,
            // Verified 0.1.15, 2026-10-10 (B1): `mimo providers whoami --pure`
            // answers inside the variable's directory and the config, cache,
            // data and state trees move there, nothing lands under the home.
            // The credential location per root is documented, not verified
            // (P8b entry condition, like every other row).
            instanceSupport: .signInRoot(variable: "MIMOCODE_HOME", layout: .direct)),
        UsageAccountDescriptor(
            id: "muse", displayName: "Meta Muse", group: .provider,
            clientProviderID: "muse-code",
            // `muse login` prints a device code in the terminal. The credential
            // file is checked for presence only and never read. `muse logout`
            // is documented and non-interactive.
            signInCapability: .terminalCLI(
                command: "muse", instruction: "muse login",
                check: .credentialFilePresent(relativePath: ".config/muse/auth.json")),
            keyCapability: .storedOnly,
            quotaSource: .museUsage,
            signOut: ["logout"],
            terminalSignInCommand: ["muse", "login"]),
        UsageAccountDescriptor(
            id: "zai", displayName: "Z.ai (GLM)", group: .provider,
            clientProviderID: "glm",
            // Z.ai documents a key only (matrix L17, VDr): route (c). No
            // key-page URL is verified; the documented quick-start guide that
            // names where the key sits ("Plan Overview") opens instead, and
            // the UI calls it a guide, not a key page.
            signInCapability: .apiKeyPage(URL(string: "https://docs.z.ai/devpack/quick-start")!, .guide),
            keyCapability: .storedOnly,
            quotaSource: .none,
            instanceSupport: .keyOnly),
        UsageAccountDescriptor(
            id: "antigravity", displayName: "Antigravity", group: .provider,
            clientProviderID: "antigravity",
            signInCapability: .terminalCLI(
                command: "agy", instruction: "agy acp --login",
                check: .antigravityModels),
            keyCapability: .storedOnly,
            quotaSource: .antigravityStatusLine,
            terminalSignInCommand: ["agy", "acp", "--login"]),
        UsageAccountDescriptor(
            id: "cursor", displayName: "Cursor", group: .provider,
            clientProviderID: "cursor",
            signInCapability: .backgroundCLI(
                command: "cursor-agent", arguments: ["login"], check: .cursorAgentStatus),
            keyCapability: .storedOnly,
            quotaSource: .none,
            signOut: ["logout"],
            organizationSource: .cursorTeamSpend,
            instanceSupport: .unsupported(
                reason: "Cursor dokumentiert kein Wurzelverzeichnis für weitere Konten.")),
        UsageAccountDescriptor(
            id: "opencode", displayName: "OpenCode", group: .router,
            clientProviderID: "opencode",
            signInCapability: .terminalCLI(
                command: "opencode", instruction: "opencode auth login", check: .openCodeAuthList),
            keyCapability: .verifiedBy(.openCodeGoUsage),
            quotaSource: .openCodeGoUsage,
            instanceSupport: .unsupported(
                reason: "OpenCode dokumentiert kein Wurzelverzeichnis für weitere Konten."),
            terminalSignInCommand: ["opencode", "auth", "login"]),
        UsageAccountDescriptor(
            id: "kilo", displayName: "Kilo Code", group: .router,
            clientProviderID: "kilo-code",
            // Kilo documents both routes: `/connect` in the TUI and
            // `kilo auth login`, a browser sign-in that may open the browser.
            // The row stays on `/connect` in Terminal until a sandbox check
            // shows `kilo auth login` completing without TUI input (plan P2).
            signInCapability: .terminalCLI(
                command: "kilo", instruction: "/connect",
                check: .credentialFilePresent(relativePath: ".local/share/kilo/auth.json")),
            keyCapability: .storedOnly,
            quotaSource: .none,
            // Single instance (ADR-021 amended decision 1): no root variable
            // is documented for the Kilo CLI.
            instanceSupport: .unsupported(
                reason: "Kilo Code dokumentiert kein Wurzelverzeichnis für weitere Konten.")),
        UsageAccountDescriptor(
            id: "openrouter", displayName: "OpenRouter", group: .router,
            clientProviderID: nil,
            // The documented PKCE flow (ADR-021 amended decision 4): the
            // browser sign-in issues a key, stored like a typed one.
            signInCapability: .oauthPKCE,
            keyCapability: .verifiedBy(.openRouterKey),
            quotaSource: .openRouterKey,
            organizationSource: .openRouterCredits,
            instanceSupport: .keyOnly,
            keyPage: URL(string: "https://openrouter.ai/settings/keys")!),
    ]

    /// The OpenRouter PKCE authorization page (ADR-021 amended decision 4);
    /// the opener appends the loopback callback, challenge and state.
    public static let openRouterAuthorizationPage = URL(string: "https://openrouter.ai/auth")!

    /// Every host a sign-in may open in the browser (ADR-021 amendment
    /// 2026-10-24): the PKCE authorization page and the official key pages.
    /// Opened only, never requested; a page off this list never opens.
    public static let signInPageHosts: Set<String> = [
        "openrouter.ai", "platform.deepseek.com", "platform.kimi.ai",
        "console.mistral.ai", "docs.z.ai",
    ]

    /// Whether AISM may hand this page to the browser: https and a host
    /// from `signInPageHosts`, nothing else.
    public static func isDocumentedSignInPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return signInPageHosts.contains(host)
    }

    /// Clients without a usage account (owner decision D1 = (b), plan F7):
    /// they sign in inside their own app and document no status command.
    /// Their integration rows stay; a key stored under the id before can
    /// only be removed. Not in `all`, so `descriptor(id:)` returns nil.
    public static let unsupported: [UnsupportedUsageAccount] = [
        // Owner decision 2026-11-25: Google's account is Antigravity.
        UnsupportedUsageAccount(
            id: "gemini", clientProviderID: "gemini-cli",
            reason: "Google-Anmeldung und Kontingent laufen über Antigravity.")
    ]

    public static func descriptor(id: String) -> UsageAccountDescriptor? {
        all.first { $0.id == id }
    }

    public static func account(forClientProvider providerID: String) -> UsageAccountDescriptor? {
        all.first { $0.clientProviderID == providerID }
    }
}

public extension UsageAccountDescriptor {
    /// Whether sign-in is known only from a credential file the client writes.
    var checksCredentialFile: Bool {
        if case .credentialFilePresent = signInCheck { return true }
        return false
    }
}
