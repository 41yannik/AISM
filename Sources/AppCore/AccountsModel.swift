import Foundation
import AccountKit
import DomainCore
import UIModel
import SessionSourceKit

/// Sign-in state and provider-reported limit for every account in
/// `UsageAccountCatalog`. Feeds the settings rows and the panel's usage
/// overview. Only documented sources are used (ADR-021): AISM starts the
/// provider's own login, reads documented status commands, keeps API keys in
/// the Keychain and asks documented balance endpoints.
@MainActor
public final class AccountsModel: ObservableObject {
    public struct Account: Equatable, Identifiable, Sendable {
        public let descriptor: UsageAccountDescriptor
        /// The sign-in method's state (ADR-021 amendment 2026-10-09, A1):
        /// what the client's status command or credential file said, or
        /// `.notCheckable` for a client that only signs in inside its TUI.
        public var cliSignIn: AccountSignInState
        /// The key method's state: whether AISM's own Keychain item holds a
        /// key. Independent of `cliSignIn`.
        public var key: AccountKeyState
        public var quota: AccountQuotaState
        /// Numbers from the provider's own local files, for accounts without a
        /// documented quota (ADR-021 addendum). Never a quota.
        public var providerFacts: UsageProviderFacts?
        /// What this app run saw consumed on a balance account (DeepSeek):
        /// its models' tokens in live sessions and the balance difference
        /// since the first reading. In memory only, never a computed cost.
        public var consumption: BalanceConsumption?
        /// The opt-in organization method (ADR-021 amendment, P4): what the
        /// admin or management key in its own Keychain slot reported. Nil
        /// while no such key is stored. Its outcome never changes `signIn`
        /// or `quota`, which belong to the default method.
        public var organization: AccountOrganizationState?
        /// Which account of the provider this is (plan P8). Instance 1 is
        /// the one AISM always had; its `id` stays the bare catalog id.
        public let instance: AccountInstanceID
        /// Optional user label for added instances (plan P8b), nil for instance 1.
        public var label: String?
        /// Optional isolated root path for added sign-in instances (plan P8b).
        public var rootPath: String?
        /// True when `rootPath` is an AISM-managed directory removable on instance deletion.
        public var isRootRemovable: Bool
        /// The key of every id-keyed state in this model, the Keychain
        /// account name and the control-id suffix: `instance.rawValue`.
        public var id: String { instance.rawValue }
        /// Card and message title: `"Provider · Label"` for labelled instances,
        /// else `descriptor.displayName`.
        public var displayName: String {
            if let label, !label.isEmpty {
                return "\(descriptor.displayName) · \(label)"
            }
            return descriptor.displayName
        }
        /// True whenever either the API-key slot or the organization slot is
        /// unreadable without user authorization (P7b dual-method visibility).
        public var hasInaccessibleSecret: Bool {
            key == .inaccessible || organization == .inaccessible
        }

        public init(
            descriptor: UsageAccountDescriptor,
            cliSignIn: AccountSignInState,
            key: AccountKeyState,
            quota: AccountQuotaState,
            providerFacts: UsageProviderFacts? = nil,
            consumption: BalanceConsumption? = nil,
            organization: AccountOrganizationState? = nil,
            instance: AccountInstanceID? = nil,
            label: String? = nil,
            rootPath: String? = nil,
            isRootRemovable: Bool = false
        ) {
            self.descriptor = descriptor
            let resolved = instance ?? .first(descriptor.id)
            // Review P8a r4, finding 3: every other site fails closed on a
            // descriptor/instance mismatch, so does the account itself.
            precondition(
                resolved.provider == descriptor.id,
                "account instance \(resolved.rawValue) does not belong to \(descriptor.id)")
            self.instance = resolved
            self.label = label
            self.rootPath = rootPath
            self.isRootRemovable = isRootRemovable
            self.cliSignIn = cliSignIn
            self.key = key
            self.quota = quota
            self.providerFacts = providerFacts
            self.consumption = consumption
            self.organization = organization
        }

        /// The pre-P7 shape: one combined state. `.keyStored` and
        /// `.keyInaccessible` become the key method, everything else the
        /// sign-in method.
        public init(
            descriptor: UsageAccountDescriptor,
            signIn: AccountSignInState,
            quota: AccountQuotaState,
            providerFacts: UsageProviderFacts? = nil,
            consumption: BalanceConsumption? = nil,
            organization: AccountOrganizationState? = nil,
            instance: AccountInstanceID? = nil,
            label: String? = nil,
            rootPath: String? = nil,
            isRootRemovable: Bool = false
        ) {
            let split: (AccountSignInState, AccountKeyState)
            switch signIn {
            case .keyStored: split = (.signedOut, .stored)
            case .keyInaccessible: split = (.signedOut, .inaccessible)
            default: split = (signIn, .none)
            }
            self.init(
                descriptor: descriptor, cliSignIn: split.0, key: split.1, quota: quota,
                providerFacts: providerFacts, consumption: consumption,
                organization: organization, instance: instance,
                label: label, rootPath: rootPath, isRootRemovable: isRootRemovable)
        }

        /// The one state the rows and the overview still show (P7b gives
        /// each method its own line): a connected sign-in first, then the
        /// key, then whatever the sign-in check found.
        public var signIn: AccountSignInState {
            Self.combined(cliSignIn: cliSignIn, key: key)
        }

        public static func combined(
            cliSignIn: AccountSignInState, key: AccountKeyState
        ) -> AccountSignInState {
            if cliSignIn.isConnected { return cliSignIn }
            switch key {
            case .inaccessible: return .keyInaccessible
            case .stored: return .keyStored
            case .readFailed: return .checkFailed
            case .none: return cliSignIn
            }
        }

        /// Whether the sign-in method is confirmed: the provider's own
        /// status command said so. A found credential file never counts.
        public var isSignInVerified: Bool {
            if case .signedIn = cliSignIn { return true }
            return false
        }

        /// Whether the key method is confirmed: a documented balance
        /// endpoint accepted the stored key (a current reading). A key that
        /// is only stored, was rejected or not yet read never counts, and a
        /// `storedOnly` or handed-over key never can (ADR-021 A1).
        public var isKeyVerified: Bool {
            guard key == .stored, case .verifiedBy = descriptor.keyCapability,
                case .current = quota
            else { return false }
            return true
        }

        /// Whether the account is verified rather than assumed: either
        /// method is (AGENTS.md rule 1).
        public var isVerified: Bool { isSignInVerified || isKeyVerified }
    }

    /// Session provider ids of accounts with a stored API key, readable or
    /// not: a key that reads „Zugriff nicht erlaubt“ is still stored, so its
    /// provider keeps its hover-usage row (plan P2).
    nonisolated public static func storedKeyProviderIDs(_ accounts: [Account]) -> Set<String> {
        Set(
            accounts
                .filter { $0.key == .stored || $0.key == .inaccessible }
                .compactMap(\.descriptor.clientProviderID))
    }

    /// Everything that touches the system, injected for tests.
    public struct Environment {
        public var secrets: AccountSecretStore
        public var fetcher: AccountBalanceFetcher
        /// Resolves a CLI outside the GUI `PATH`.
        public var executablePath: (String) -> String?
        /// Runs a status command; nil when it cannot launch or times out.
        public var runStatus: (String, [String]) async -> (exitCode: Int32, stdout: String, stderr: String)?
        /// Whether `~/<relativePath>` exists. The file is never read.
        public var homeFileExists: (String) -> Bool
        /// A fingerprint of `~/<relativePath>` (existence, size, mtime,
        /// inode; never the contents), nil when it does not exist. Tells a
        /// login that wrote a credential from a stale file that stayed.
        public var homeFileFingerprint: (String) -> String?
        /// The Claude status-line snapshot, if one was written.
        public var claudeSnapshot: () -> ClaudeQuotaSnapshot?
        /// Codex windows from the freshest live rollout sample.
        public var codexWindows: @MainActor () -> (windows: [UsageWindow], observedAt: Date)?
        /// One pass over Codex's own session logs: the last windows (used
        /// without a live sample) and the last reported plan. Called at most
        /// once per account check, off the main actor.
        public var codexLogs: @Sendable () -> CodexQuotaFile.Report
        /// Modification time of `~/<relativePath>` from `stat`, never the
        /// contents; nil when it does not exist.
        public var homeFileModified: (String) -> Date?
        /// Asks the Codex CLI at this path for its current limits through
        /// `codex app-server` (ADR-021 amendment 2026-10-07); nil on any
        /// failure. Called only inside a refresh pass.
        public var codexLiveQuota: (String) async -> CodexAppServerQuota.Reading?
        /// Asks the Claude Code CLI at this path for its current limits
        /// through its `get_usage` control request (ADR-021 amendment
        /// 2026-10-08); nil on any failure. Called only inside a refresh pass.
        public var claudeLiveQuota: (String) async -> ClaudeUsageQuota.Reading?
        /// Antigravity CLI status-line quota snapshot (local file, wired in Wave 1B).
        public var antigravitySnapshot: @Sendable () -> (windows: [UsageWindow], observedAt: Date)?
        /// Asks Antigravity CLI at this path for its current limits through
        /// `/usage` (ADR-021 amendment 2026-11-25); nil on any failure. Called
        /// only after `agy models` confirmed the sign-in.
        public var antigravityLiveQuota: @Sendable (String) async -> [UsageWindow]?
        /// Meta Muse live quota through `muse usage --json` (local subprocess, wired in Wave 1B).
        public var museLiveQuota: @Sendable (String) async -> MuseUsageQuota.Reading?
        /// Local usage numbers of the live sessions of one client provider,
        /// or nil (Grok only today).
        public var providerFacts: @MainActor (String) -> UsageProviderFacts?
        /// Tokens of live sessions, of any client, on models whose id starts
        /// with the given prefix, or nil when there are none.
        public var sessionModelTokens: @MainActor (String) -> (totals: UsageTokenTotals, incomplete: Bool)?
        /// Runs the provider's own login command in the background (no
        /// Terminal window) and returns when it ends. The third argument is
        /// the catalog command (`claude`, `muse`), so the child environment
        /// can apply that command's overlay.
        public var runLogin: (String, [String], String, CLILoginRunner.Handle) async -> CLILoginRunner.Outcome
        /// Runs the provider's own logout command in the background and
        /// returns when it ends or its short timeout passes. The third
        /// argument is the catalog command, same as `runLogin`.
        public var runLogout: (String, [String], String) async -> CLILoginRunner.Outcome
        /// Runs the client command that takes an API key on its standard
        /// input (`codex login --with-api-key`, ADR-021 A1). The payload is
        /// the third argument; it never appears in the arguments.
        public var runKeyHandOver: (String, [String], Data) async -> CLILoginRunner.Outcome
        /// Opens a visible Terminal window that runs the client at this
        /// path with no arguments, for a client that signs in only inside
        /// its own TUI (`terminalCLI`). The second argument is the catalog
        /// command, so the launched client gets that command's environment
        /// overlay. Nothing but the executable path and that overlay is
        /// passed: no key, no secret. Returns false when no window opened.
        /// Executable path, catalog command, and whether Terminal runs the
        /// executable (a TUI route) or opens a window for the user to type
        /// the catalog's `terminalSignInCommand` (`open` passes no argv).
        public var openTerminal: (String, String, Bool) async -> Bool
        /// Opens the one-shot loopback listener of a browser sign-in for the
        /// flow's expected `state` (ADR-021 amended decision 4). Nil when it
        /// could not be opened.
        public var startOAuthListener: (String) async -> OAuthLoopbackHandle?
        /// Opens the OpenRouter authorization page in the browser for the
        /// listener's port, the S256 challenge and the state. Returns false
        /// when nothing opened.
        public var openOpenRouterSignIn: (UInt16, String, String) -> Bool
        /// Opens a catalog sign-in page (`apiKeyPage`) in the browser.
        /// Only a URL `UsageAccountCatalog.isDocumentedSignInPage` accepts
        /// reaches it. Returns false when nothing opened. Tests leave the
        /// default, which opens nothing.
        public var openSignInPage: @MainActor (URL) -> Bool
        /// Hands the foreground to whatever opens next (the browser) by
        /// making AISM stop being the active app. Called before a browser
        /// sign-in starts and before a link opens; never to come back.
        public var yieldActivation: @MainActor () -> Void
        /// Orders the settings window out (it stays alive) for a browser
        /// hand-off, and orders it back without activating when asked.
        public var hideSettings: @MainActor () -> Void
        public var restoreSettings: @MainActor () -> Void
        /// Optional preferences store backing added account instances (P8b).
        public var settingsStore: SettingsStore?
        /// Base Application Support directory where AISM creates managed
        /// account roots under `<managedRootsApplicationSupport>/account-roots/<id>`.
        public var managedRootsApplicationSupport: URL?
        /// Provider home path used for default-root collision checks.
        public var providerHomePath: String?
        /// Providers whose per-root token separation an operator check with a
        /// real account has confirmed (B1 record, P8b entry condition). A
        /// `.signInRoot` provider outside this set offers no further account:
        /// if the client keeps one shared Keychain item, the second login would
        /// overwrite the first and two rows would show one account as two.
        public var tokenSeparationVerifiedProviders: Set<String>
        /// Root-aware subprocess overrides for added sign-in instances (P8b).
        /// When nil, instance 1 uses the base closures above.
        public typealias StatusResult = (exitCode: Int32, stdout: String, stderr: String)
        public typealias StatusWithEnvironment = (
            String, [String], [String: String]
        ) async -> StatusResult?
        public typealias LoginWithEnvironment = (
            String, [String], String, [String: String], CLILoginRunner.Handle
        ) async -> CLILoginRunner.Outcome
        public var runStatusWithEnvironment: StatusWithEnvironment?
        public var runLoginWithEnvironment: LoginWithEnvironment?
        public var runLogoutWithEnvironment: ((String, [String], String, [String: String]) async -> CLILoginRunner.Outcome)?
        public var runKeyHandOverWithEnvironment: ((String, [String], Data, [String: String]) async -> CLILoginRunner.Outcome)?
        public var codexLiveQuotaWithEnvironment: ((String, [String: String]) async -> CodexAppServerQuota.Reading?)?
        public var claudeLiveQuotaWithEnvironment: ((String, [String: String]) async -> ClaudeUsageQuota.Reading?)?
        public var codexLogsAtRoot: (@Sendable (URL) -> CodexQuotaFile.Report)?
        public var fileExistsAtPath: ((String) -> Bool)?
        public var fileFingerprintAtPath: ((String) -> String?)?
        public var fileModifiedAtPath: ((String) -> Date?)?
        /// Optional callback invoked once after init with the created model
        /// (allows AppDelegate to attach hover gates and live fact observers).
        public var onAccountsReady: @MainActor (AccountsModel) -> Void
        /// Optional callback invoked when account sign-in or quota state updates.
        public var onAccountsStateChanged: @MainActor () -> Void
        public var now: () -> Date
        /// Pause before the single automatic re-check of a failed status.
        public var checkRetryDelay: TimeInterval
        /// While the overview or the settings stay open, a refresh runs this
        /// often, so an open overview never keeps an old value. Longer than
        /// the one-minute throttle of the live reads, so each tick asks.
        public var autoRefreshInterval: TimeInterval

        public init(
            secrets: AccountSecretStore,
            fetcher: AccountBalanceFetcher,
            executablePath: @escaping (String) -> String?,
            runStatus: @escaping (String, [String]) async -> (exitCode: Int32, stdout: String, stderr: String)?,
            homeFileExists: @escaping (String) -> Bool,
            homeFileFingerprint: ((String) -> String?)? = nil,
            claudeSnapshot: @escaping () -> ClaudeQuotaSnapshot?,
            codexWindows: @escaping @MainActor () -> (windows: [UsageWindow], observedAt: Date)?,
            codexLogs: @escaping @Sendable () -> CodexQuotaFile.Report = { CodexQuotaFile.Report() },
            homeFileModified: @escaping (String) -> Date? = { _ in nil },
            codexLiveQuota: @escaping (String) async -> CodexAppServerQuota.Reading? = { _ in nil },
            claudeLiveQuota: @escaping (String) async -> ClaudeUsageQuota.Reading? = { _ in nil },
            antigravitySnapshot: @escaping @Sendable () -> (windows: [UsageWindow], observedAt: Date)? = { nil },
            antigravityLiveQuota: @escaping @Sendable (String) async -> [UsageWindow]? = { _ in nil },
            museLiveQuota: @escaping @Sendable (String) async -> MuseUsageQuota.Reading? = { _ in nil },
            providerFacts: @escaping @MainActor (String) -> UsageProviderFacts? = { _ in nil },
            sessionModelTokens:
                @escaping @MainActor (String)
                -> (totals: UsageTokenTotals, incomplete: Bool)? = { _ in nil },
            runLogin:
                @escaping (String, [String], String, CLILoginRunner.Handle) async
                -> CLILoginRunner.Outcome,
            runLogout: @escaping (String, [String], String) async -> CLILoginRunner.Outcome = { _, _, _ in .launchFailed },
            runKeyHandOver: @escaping (String, [String], Data) async -> CLILoginRunner.Outcome = { _, _, _ in .launchFailed },
            settingsStore: SettingsStore? = nil,
            managedRootsApplicationSupport: URL? = nil,
            providerHomePath: String? = nil,
            tokenSeparationVerifiedProviders: Set<String> = [],
            runStatusWithEnvironment:
                ((String, [String], [String: String]) async -> (exitCode: Int32, stdout: String, stderr: String)?)? = nil,
            runLoginWithEnvironment:
                ((String, [String], String, [String: String], CLILoginRunner.Handle) async -> CLILoginRunner.Outcome)? = nil,
            runLogoutWithEnvironment:
                ((String, [String], String, [String: String]) async -> CLILoginRunner.Outcome)? = nil,
            runKeyHandOverWithEnvironment:
                ((String, [String], Data, [String: String]) async -> CLILoginRunner.Outcome)? = nil,
            codexLiveQuotaWithEnvironment:
                ((String, [String: String]) async -> CodexAppServerQuota.Reading?)? = nil,
            claudeLiveQuotaWithEnvironment:
                ((String, [String: String]) async -> ClaudeUsageQuota.Reading?)? = nil,
            codexLogsAtRoot: (@Sendable (URL) -> CodexQuotaFile.Report)? = nil,
            fileExistsAtPath: ((String) -> Bool)? = nil,
            fileFingerprintAtPath: ((String) -> String?)? = nil,
            fileModifiedAtPath: ((String) -> Date?)? = nil,
            onAccountsReady: @escaping @MainActor (AccountsModel) -> Void = { _ in },
            onAccountsStateChanged: @escaping @MainActor () -> Void = {},
            openTerminal: @escaping (String, String, Bool) async -> Bool = { _, _, _ in false },
            startOAuthListener: @escaping (String) async -> OAuthLoopbackHandle? = { _ in nil },
            openOpenRouterSignIn: @escaping (UInt16, String, String) -> Bool = { _, _, _ in false },
            openSignInPage: @escaping @MainActor (URL) -> Bool = { _ in false },
            yieldActivation: @escaping @MainActor () -> Void = {},
            hideSettings: @escaping @MainActor () -> Void = {},
            restoreSettings: @escaping @MainActor () -> Void = {},
            now: @escaping () -> Date = Date.init,
            checkRetryDelay: TimeInterval = 30,
            autoRefreshInterval: TimeInterval = 75
        ) {
            self.secrets = secrets
            self.fetcher = fetcher
            self.executablePath = executablePath
            self.runStatus = runStatus
            self.homeFileExists = homeFileExists
            // Without a real fingerprint, presence is all there is: an
            // existing file then never reads as a new login.
            self.homeFileFingerprint =
                homeFileFingerprint
                ?? { homeFileExists($0) ? "present" : nil }
            self.claudeSnapshot = claudeSnapshot
            self.codexWindows = codexWindows
            self.codexLogs = codexLogs
            self.homeFileModified = homeFileModified
            self.codexLiveQuota = codexLiveQuota
            self.claudeLiveQuota = claudeLiveQuota
            self.antigravitySnapshot = antigravitySnapshot
            self.antigravityLiveQuota = antigravityLiveQuota
            self.museLiveQuota = museLiveQuota
            self.providerFacts = providerFacts
            self.sessionModelTokens = sessionModelTokens
            self.runLogin = runLogin
            self.runLogout = runLogout
            self.runKeyHandOver = runKeyHandOver
            self.openTerminal = openTerminal
            self.startOAuthListener = startOAuthListener
            self.openOpenRouterSignIn = openOpenRouterSignIn
            self.openSignInPage = openSignInPage
            self.yieldActivation = yieldActivation
            self.hideSettings = hideSettings
            self.restoreSettings = restoreSettings
            self.settingsStore = settingsStore
            self.managedRootsApplicationSupport = managedRootsApplicationSupport
            self.providerHomePath = providerHomePath
            self.tokenSeparationVerifiedProviders = tokenSeparationVerifiedProviders
            self.runStatusWithEnvironment = runStatusWithEnvironment
            self.runLoginWithEnvironment = runLoginWithEnvironment
            self.runLogoutWithEnvironment = runLogoutWithEnvironment
            self.runKeyHandOverWithEnvironment = runKeyHandOverWithEnvironment
            self.codexLiveQuotaWithEnvironment = codexLiveQuotaWithEnvironment
            self.claudeLiveQuotaWithEnvironment = claudeLiveQuotaWithEnvironment
            self.codexLogsAtRoot = codexLogsAtRoot
            self.fileExistsAtPath = fileExistsAtPath
            self.fileFingerprintAtPath = fileFingerprintAtPath
            self.fileModifiedAtPath = fileModifiedAtPath
            self.onAccountsReady = onAccountsReady
            self.onAccountsStateChanged = onAccountsStateChanged
            self.now = now
            self.checkRetryDelay = checkRetryDelay
            self.autoRefreshInterval = autoRefreshInterval
        }
    }

    /// Balance endpoints are asked at most this often unless forced.
    public static let balanceRefreshInterval: TimeInterval = 60

    @Published public private(set) var accounts: [Account]
    @Published public private(set) var lastActionMessage: String?
    /// The last action result per account, for the account's detail sheet.
    @Published public private(set) var actionMessages: [String: String] = [:]
    /// Accounts whose provider login is running in the background.
    @Published public private(set) var signingIn: Set<String> = []
    /// Accounts whose browser sign-in (OAuth PKCE) waits for the browser.
    /// Kept apart from `signingIn`: its cancel ends the loopback listener,
    /// not a CLI.
    @Published public private(set) var browserSigningIn: Set<String> = []
    /// Accounts currently opening a Terminal sign-in window (double-click guard, D-08).
    private var terminalSigningIn: Set<String> = []
    /// Accounts whose provider logout is running in the background.
    @Published public private(set) var signingOut: Set<String> = []
    /// Accounts whose stored key is being handed to the client. Kept apart
    /// from `signingIn`: a hand-over has no browser step and no cancel handle.
    @Published public private(set) var handingOverKey: Set<String> = []
    /// Clients without a usage account (plan F7) whose bare Keychain item
    /// still exists. Only the item's existence is kept; its value is never.
    @Published public private(set) var storedUnsupportedKeys: Set<String> = []
    /// A refresh pass is running (or queued behind the running one).
    @Published public private(set) var isRefreshing = false
    /// What the last forced refresh („Aktualisieren“) brought back.
    @Published public private(set) var forcedRefreshOutcome: ForcedRefreshOutcome?

    /// Result of one forced refresh. `sequence` grows per forced pass, so the
    /// same answer twice still reads as a new event.
    public struct ForcedRefreshOutcome: Equatable, Sendable {
        public let sequence: Int
        /// Some account reports a value observed later than before the pass.
        public let foundNewerData: Bool
    }

    /// A logout is quick; past this the run is ended and the state re-checked.
    public static let signOutTimeout: TimeInterval = 20

    private let environment: Environment
    /// Accounts whose „Zugriff erlauben“ runs, from the click to the recheck.
    private var authorizingKeychain: Set<String> = []
    /// Interactive reads whose system prompt may be open. Such a read holds
    /// the store's process-wide lock until the user answers, so any other
    /// Keychain call from the main actor would wait with it and freeze the
    /// app. Passes, rechecks and saves therefore start only while no prompt
    /// is open (`beginKeychainReads`), a prompt opens only once none of them
    /// runs, and the synchronous removals are refused meanwhile
    /// (`keychainPromptRefuses`).
    private var openKeychainPrompts = 0
    private var keychainPromptWaiters: [CheckedContinuation<Void, Never>] = []
    /// Passes, rechecks and saves in flight. Each calls the Keychain on the
    /// main actor between its awaits.
    private var keychainReaders = 0
    private var keychainReaderWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastBalanceFetch: [String: Date] = [:]
    /// Organization endpoints keep their own throttle and revision, so a
    /// saved or removed admin key never drops the default method's fetch in
    /// flight, and the other way round.
    private var lastOrganizationFetch: [String: Date] = [:]
    private var organizationRevision: [String: Int] = [:]
    /// The first balance reading per account in this run. Never persisted,
    /// so every app start begins without a baseline.
    private var balanceBaselines = BalanceBaselines()

    /// Balance accounts whose card shows the tokens of live sessions on the
    /// provider's own models, keyed by account id. The DeepSeek balance pays
    /// for `deepseek-…` models in any client using that key.
    static let sessionModelPrefixes: [String: String] = ["deepseek": "deepseek-"]
    /// Per-instance Codex live attempt timestamp (throttled to 60 s unless forced).
    private var lastCodexLiveAttemptByID: [String: Date] = [:]
    /// Per-instance Codex plan from its last live `account/rateLimits/read` answer.
    private var lastCodexLivePlanByID: [String: (plan: CodexPlan?, observedAt: Date)] = [:]
    /// Cached `auth.json` mtime per Codex instance so hover gates do no file I/O.
    private var codexSignInModifiedAtByID: [String: Date] = [:]
    private var codexLogOwners: [String: CodexLogOwner] = [:]
    /// Per-instance Claude live attempt timestamp (throttled to 60 s unless forced).
    private var lastClaudeLiveAttemptByID: [String: Date] = [:]
    /// Per-instance Muse live attempt timestamp (throttled to 60 s unless forced).
    private var lastMuseLiveAttemptByID: [String: Date] = [:]
    private var lastAntigravityLiveAttemptByID: [String: Date] = [:]
    private var antigravitySignInSeenAtByID: [String: Date] = [:]
    /// Per-instance timestamp when Claude Code reported `rate_limits_available: false`.
    private var claudeNoLimitAtByID: [String: Date] = [:]
    /// Per-instance Claude sign-in observation gate (plan F10).
    private var claudeSignInSeenAtByID: [String: Date] = [:]
    private var claudeSignInSeenByID: [String: AccountSignInState] = [:]
    private var claudeSignInSeenMethodByID: [String: ClaudeAuthMethod] = [:]
    /// The method reported by the latest `claude auth status` per instance.
    private var claudeCheckedMethodByID: [String: ClaudeAuthMethod] = [:]
    /// Refreshes while a surface stays open; nil while none is.
    private var autoRefreshTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var loginHandles: [String: CLILoginRunner.Handle] = [:]
    /// The pending browser sign-in per account. Verifier, state and code
    /// live only in that flow and are never stored.
    private var browserSignIns: [String: BrowserSignIn] = [:]
    private var retryTask: Task<Void, Never>?
    /// A refresh that arrived while one was running. One follow-up is enough.
    /// A forced request upgrades that follow-up.
    private var queuedRefresh = false
    private var queuedRefreshForce = false
    /// Bumped when a newer sign-in or removal supersedes an in-flight fetch.
    /// A result is applied only while its revision is still current.
    private var revision: [String: Int] = [:]

    public init(environment: Environment) {
        self.environment = environment
        self.accounts = Self.buildInitialAccounts(from: environment)
        environment.onAccountsReady(self)
    }

    private var registryHomePath: String {
        environment.providerHomePath ?? NSHomeDirectory()
    }

    private static func resolvedManagedRootsApplicationSupport(from environment: Environment) -> URL? {
        environment.managedRootsApplicationSupport
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("AISessionMonitor", isDirectory: true)
    }

    private static func buildInitialAccounts(from environment: Environment) -> [Account] {
        let registry =
            environment.settingsStore?.accountInstances(
                home: environment.providerHomePath ?? NSHomeDirectory()) ?? .empty
        let appSupport = resolvedManagedRootsApplicationSupport(from: environment)
        var list: [Account] = []
        for descriptor in UsageAccountCatalog.all {
            list.append(
                Account(descriptor: descriptor, cliSignIn: .unknown, key: .none, quota: .notConnected))
            for record in registry.instances(of: descriptor.id) {
                list.append(
                    Account(
                        descriptor: descriptor, cliSignIn: .unknown, key: .none,
                        quota: .notConnected, instance: record.instance,
                        label: AccountInstanceRecord.sanitizedLabel(record.label),
                        rootPath: record.rootPath,
                        isRootRemovable: record.isRootRemovable(in: appSupport)))
            }
        }
        return list
    }

    /// All accounts belonging to one catalog provider (instance 1 plus added instances).
    public func instances(of provider: String) -> [Account] {
        accounts.filter { $0.instance.provider == provider }
            .sorted { $0.instance.number < $1.instance.number }
    }

    public func account(id: String) -> Account? {
        accounts.first { $0.id == id }
    }

    public func actionMessage(for id: String) -> String? { actionMessages[id] }

    /// Clears transient action feedback when the settings window closes.
    public func clearTransientFeedback() {
        lastActionMessage = nil
        actionMessages = [:]
    }

    /// Immediately pulls in-memory local usage facts (e.g. Grok tokens, cost,
    /// rate-limit) and session model tokens without waiting for the 75 s timer.
    public func syncLiveProviderFacts() {
        for account in accounts {
            let id = account.id
            if account.instance.isFirst, let client = account.descriptor.clientProviderID {
                let facts = environment.providerFacts(client)
                update(id) { $0.providerFacts = facts }
            }
            updateConsumption(id)
        }
    }

    /// Hover-card quota gate for one client provider (instance 1). Prevents
    /// stale `claude-code.json` or pre-login session samples from leaking
    /// after sign-out, account switch, `claudeNoLimitAt`, or API-key login.
    public func hoverQuotaGate(forClientProvider providerID: String) -> AccountHoverQuotaGate {
        guard let account = account(forClientProvider: providerID) else { return .unchecked }
        let id = account.id
        switch account.descriptor.quotaSource {
        case .claudeStatusLine:
            if account.cliSignIn == .signedOut || account.cliSignIn == .clientMissing {
                return .signedOut
            }
            if claudeNoLimitAtByID[id] != nil || account.quota == .notProvided {
                return .suppressSubscriptionUseTokens
            }
            if let method = claudeSignInSeenMethodByID[id],
                method == .apiKey || method == .apiKeyHelper
            {
                return .suppressSubscriptionUseTokens
            }
            if account.cliSignIn.isConnected {
                return .allowSubscription(observedAfter: claudeSignInSeenAtByID[id])
            }
            return .unchecked
        case .codexRollout:
            if account.cliSignIn == .signedOut || account.cliSignIn == .clientMissing {
                return .signedOut
            }
            if account.cliSignIn == .signedIn(plan: "API-Schlüssel") {
                return .suppressSubscriptionUseTokens
            }
            if account.cliSignIn.isConnected {
                return .allowSubscription(observedAfter: codexSignInModifiedAtByID[id])
            }
            return .unchecked
        default:
            return .unchecked
        }
    }

    private func say(_ message: String, for id: String) {
        lastActionMessage = message
        actionMessages[id] = message
    }

    /// Counts a pass or recheck once no Keychain prompt is open.
    private func beginKeychainReads() async {
        while openKeychainPrompts > 0 {
            await withCheckedContinuation { keychainPromptWaiters.append($0) }
        }
        keychainReaders += 1
    }

    private func endKeychainReads() {
        keychainReaders -= 1
        if keychainReaders == 0 { Self.resumeAll(&keychainReaderWaiters) }
    }

    /// Counts a prompt once no pass or recheck runs.
    private func openKeychainPrompt() async {
        while keychainReaders > 0 {
            await withCheckedContinuation { keychainReaderWaiters.append($0) }
        }
        openKeychainPrompts += 1
    }

    private func closeKeychainPrompt() {
        openKeychainPrompts -= 1
        if openKeychainPrompts == 0 { Self.resumeAll(&keychainPromptWaiters) }
    }

    private static func resumeAll(_ waiters: inout [CheckedContinuation<Void, Never>]) {
        let resumed = waiters
        waiters = []
        for waiter in resumed { waiter.resume() }
    }

    /// Counts a save like a pass. A save that arrives while a prompt is open
    /// says so and runs after the answer: its key may come from a browser
    /// sign-in that cannot be repeated without a new key.
    private func beginKeychainSave(_ name: String, for id: String) async {
        if openKeychainPrompts > 0 {
            say("\(name): Wartet auf den offenen Schlüsselbund-Dialog …", for: id)
        }
        await beginKeychainReads()
    }

    /// True, with a message, while a Keychain prompt is open: the action's
    /// Keychain call would hold the main actor until the prompt closes.
    private func keychainPromptRefuses(_ name: String, for id: String) -> Bool {
        guard openKeychainPrompts > 0 else { return false }
        say("\(name): Erst den offenen Schlüsselbund-Dialog beantworten.", for: id)
        return true
    }

    public func account(forClientProvider providerID: String) -> Account? {
        accounts.first { $0.descriptor.clientProviderID == providerID }
    }

    /// Starts a refresh. The overview and the settings call this when they
    /// appear. A forced refresh that arrives while one is running is kept
    /// and runs once the current pass finishes, so „Aktualisieren“ is never
    /// dropped on the floor.
    public func refresh(force: Bool = false) {
        if refreshTask != nil {
            queuedRefresh = true
            if force { queuedRefreshForce = true }
            return
        }
        beginRefresh(force: force)
    }

    /// Usage overview and provider settings that are open right now. Both
    /// share this model and may be open at the same time. Anonymous count keeps
    /// existing `surfaceDidOpen()`/`surfaceDidClose()` callers compatible;
    /// `namedSurfaces` makes window-close cleanup idempotent even when
    /// `isReleasedWhenClosed = false` skips SwiftUI `onDisappear`.
    private var openSurfaces = 0
    private var namedSurfaces: Set<String> = []

    /// True while at least one UI surface (Usage Overview or Settings Providers)
    /// is open. Exposed for lifecycle tests.
    public var hasOpenSurface: Bool { openSurfaces > 0 || !namedSurfaces.isEmpty }
    public var openSurfaceCount: Int { openSurfaces + namedSurfaces.count }

    /// The usage overview or the provider settings appeared: counts it and
    /// refreshes, as each surface did on appearing before.
    public func surfaceDidOpen() {
        openSurfaces += 1
        refresh()
        startAutoRefresh()
    }

    /// Idempotent named-surface open (e.g. `"settings.providers"`).
    public func surfaceDidOpen(_ name: String) {
        namedSurfaces.insert(name)
        refresh()
        startAutoRefresh()
    }

    /// Triggers a refresh only when at least one surface is currently open
    /// (ADR-021 §4: never polls or refreshes in the background).
    public func refreshIfOpen() {
        guard hasOpenSurface else { return }
        refresh()
    }

    /// Keeps an open overview current: one refresh per
    /// `autoRefreshInterval` through the same queue as every other refresh,
    /// until the last surface closes.
    private func startAutoRefresh() {
        guard autoRefreshTask == nil else { return }
        let interval = environment.autoRefreshInterval
        guard interval > 0 else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self, self.hasOpenSurface else { return }
                self.refresh()
            }
        }
    }

    /// One of those surfaces closed. Quota requests run only while one is
    /// open (ADR-021), so once the last one closes, a queued follow-up and
    /// the delayed status retry are dropped instead of starting a network
    /// pass nobody sees, and a pending browser sign-in ends before its
    /// exchange. A pass already in flight finishes.
    public func surfaceDidClose() {
        openSurfaces = max(0, openSurfaces - 1)
        stopPollingIfAllSurfacesClosed()
    }

    /// Idempotent named-surface close. Called by both SwiftUI `onDisappear`
    /// and `NSWindow.willCloseNotification` so polling stops even when a
    /// reused `NSWindow` (`isReleasedWhenClosed = false`) stays mounted.
    public func surfaceDidClose(_ name: String) {
        namedSurfaces.remove(name)
        stopPollingIfAllSurfacesClosed()
    }

    private func stopPollingIfAllSurfacesClosed() {
        guard !hasOpenSurface else { return }
        queuedRefresh = false
        queuedRefreshForce = false
        retryTask?.cancel()
        retryTask = nil
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        for pending in browserSignIns.values { pending.cancel() }
    }

    private func beginRefresh(force: Bool) {
        isRefreshing = true
        let before = force ? evidence() : nil
        refreshTask = Task { [weak self] in
            await self?.performRefresh(force: force)
            guard let self else { return }
            if let before { self.recordForcedOutcome(before: before) }
            self.refreshTask = nil
            if self.queuedRefresh {
                let nextForce = self.queuedRefreshForce
                self.queuedRefresh = false
                self.queuedRefreshForce = false
                self.beginRefresh(force: nextForce)
                return
            }
            self.isRefreshing = false
            self.scheduleRetryAfterFailedCheck()
        }
    }

    /// What a forced pass can bring back: when each account's current value
    /// was observed (accounts without one are absent) and the provider's own
    /// local facts (Grok tokens, cost, rate limit).
    private struct RefreshEvidence {
        var observed: [String: Date] = [:]
        var facts: [String: UsageProviderFacts] = [:]
    }

    private func evidence() -> RefreshEvidence {
        var evidence = RefreshEvidence()
        for account in accounts {
            if case .current(_, let observedAt) = account.quota {
                evidence.observed[account.id] = observedAt
            }
            if case .current(_, let observedAt) = account.organization {
                evidence.observed[AccountSecretSlot.organizationKey.itemName(for: account.id)] = observedAt
            }
            if let facts = account.providerFacts { evidence.facts[account.id] = facts }
        }
        return evidence
    }

    /// Equal state publishes nothing, so a forced pass that found nothing
    /// newer says so explicitly instead of looking like a dead button. A
    /// later observation or any change in provider facts counts as newer.
    private func recordForcedOutcome(before: RefreshEvidence) {
        let after = evidence()
        let newer =
            after.observed.contains { id, date in
                before.observed[id].map { date > $0 } ?? true
            } || after.facts != before.facts
        forcedRefreshOutcome = ForcedRefreshOutcome(
            sequence: (forcedRefreshOutcome?.sequence ?? 0) + 1, foundNewerData: newer)
    }

    /// One automatic re-check when a status command gave no usable answer, so
    /// a slow first launch of a CLI does not leave the row failed until the
    /// next open. Exactly one: a CLI that never answers stays "Status nicht
    /// ermittelbar" instead of being polled. A key the Keychain would not
    /// hand over without asking („Zugriff nicht erlaubt“) never arms it: no
    /// automatic read could change that answer (plan P2).
    private func scheduleRetryAfterFailedCheck() {
        // A pass that was already running when the last surface closed must
        // not schedule network work for a surface nobody sees (ADR-021).
        guard hasOpenSurface, retryTask == nil,
            accounts.contains(where: { $0.signIn == .checkFailed })
        else { return }
        let delay = environment.checkRetryDelay
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.hasOpenSurface else { return }
            // Through the queue, never beside a running pass: a parallel pass
            // would bump revisions and drop the other pass's result.
            self.refresh()
        }
    }

    /// Awaitable refresh for tests and explicit reloads.
    public func performRefresh(force: Bool) async {
        await beginKeychainReads()
        defer { endKeychainReads() }
        // One read per Keychain slot for the whole pass; the bytes go with
        // `reads` when the pass ends.
        let reads = SecretReads(environment.secrets)
        let snapshot = accounts
        for account in snapshot {
            await recheck(account, force: force, reads: reads)
        }
        // A key stored for a client that has no usage account any more
        // (plan F7). An item that exists counts, readable or not; a failed
        // read is no evidence of one (rule 1). The value is dropped here.
        var stored: Set<String> = []
        for entry in UsageAccountCatalog.unsupported {
            switch reads.read(AccountSecretSlot.default.itemName(for: entry.id)) {
            case .value, .inaccessible: stored.insert(entry.id)
            case .missing, .failed: break
            }
        }
        storedUnsupportedKeys = stored
    }

    /// Removes the key stored for a client without a usage account (plan
    /// F7), on the user's confirmed request only. Any other id is ignored.
    public func removeUnsupportedKey(for id: String) {
        guard let entry = UsageAccountCatalog.unsupported.first(where: { $0.id == id }) else { return }
        let name = AIProviderCatalog.all.first { $0.id == entry.clientProviderID }?.displayName ?? id
        guard !keychainPromptRefuses(name, for: id) else { return }
        do {
            try environment.secrets.removeSecret(for: AccountSecretSlot.default.itemName(for: id))
            storedUnsupportedKeys.remove(id)
            say("\(name): Gespeicherter Schlüssel entfernt.", for: id)
        } catch {
            say("\(name): Schlüssel konnte nicht entfernt werden.", for: id)
        }
    }

    /// The Keychain reads of one pass or one action, always noninteractive:
    /// each item is read at most once, and nothing outlives the pass (plan
    /// P2). Only `authorizeKeychainAccess` reads interactively, and it hands
    /// its result in through `seed` instead of a second read.
    private final class SecretReads {
        private let store: AccountSecretStore
        private var reads: [String: AccountSecretRead] = [:]

        init(_ store: AccountSecretStore) { self.store = store }

        func read(_ itemName: String) -> AccountSecretRead {
            if let known = reads[itemName] { return known }
            let read = store.read(itemName, policy: .noninteractive)
            reads[itemName] = read
            return read
        }

        func seed(_ itemName: String, _ read: AccountSecretRead) {
            reads[itemName] = read
        }
    }

    // MARK: Multi-account instances (plan P8b)

    /// Adds a further account instance for a catalog provider whose
    /// `instanceSupport` allows further instances (`.signInRoot` or `.keyOnly`).
    /// Validates the label, creates a managed root (or validates an adopted
    /// existing root) without colliding with default or existing roots, persists
    /// the registry when `settingsStore` is wired, and returns the new account.
    /// Whether the detail sheet may offer a further account for `descriptor`.
    /// A key-only provider always may; a sign-in root provider only after its
    /// token separation is recorded as verified.
    public func canAddInstance(to descriptor: UsageAccountDescriptor) -> Bool {
        guard descriptor.instanceSupport.allowsFurtherInstances else { return false }
        if descriptor.instanceSupport.rootVariable != nil {
            return environment.tokenSeparationVerifiedProviders.contains(descriptor.id)
        }
        return true
    }

    @discardableResult
    public func addAccountInstance(
        provider: String, label: String, adoptedRootPath: String? = nil
    ) -> Account? {
        guard let descriptor = UsageAccountCatalog.descriptor(id: provider),
            canAddInstance(to: descriptor)
        else { return nil }
        let name = descriptor.displayName
        guard let cleanLabel = AccountInstanceRecord.sanitizedLabel(label) else {
            say("\(name): Bezeichnung ungültig.", for: provider)
            return nil
        }
        // Numbers never come back: a removed instance leaves its managed root
        // (and its sign-in) behind, and a new account must not inherit it.
        let usedNumbers =
            instances(of: provider).map(\.instance.number)
            + currentInstanceRecords().filter { $0.instance.provider == provider }
            .map(\.instance.number)
        let nextNumber = (usedNumbers.max() ?? 1) + 1
        guard var instance = AccountInstanceID(provider: provider, number: nextNumber) else {
            return nil
        }
        let managedAppSupport = Self.resolvedManagedRootsApplicationSupport(from: environment)
        var rootPath: String?
        var origin: AccountInstanceRecord.Origin = .createdByAISM
        switch descriptor.instanceSupport {
        case .keyOnly:
            origin = .createdByAISM
        case .signInRoot:
            if let adopted = adoptedRootPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                !adopted.isEmpty
            {
                guard
                    let attributes = try? FileManager.default.attributesOfItem(atPath: adopted),
                    attributes[.type] as? FileAttributeType == .typeDirectory
                else {
                    say(
                        "\(name): Kontoverzeichnis existiert nicht oder ist kein Verzeichnis.",
                        for: provider)
                    return nil
                }
                rootPath =
                    URL(fileURLWithPath: adopted).resolvingSymlinksInPath().standardizedFileURL.path
                origin = .adopted
            } else {
                let appSupport =
                    managedAppSupport
                    ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                var rootURL = AccountInstanceRecord.managedRootURL(
                    for: instance, applicationSupport: appSupport)
                // A root that already exists belongs to an earlier account
                // (removal keeps it): take the next free number instead of
                // handing its sign-in to the new one.
                while FileManager.default.fileExists(atPath: rootURL.path) {
                    guard
                        let bumped = AccountInstanceID(
                            provider: provider, number: instance.number + 1)
                    else {
                        say("\(name): Kein freies Kontoverzeichnis.", for: provider)
                        return nil
                    }
                    instance = bumped
                    rootURL = AccountInstanceRecord.managedRootURL(
                        for: instance, applicationSupport: appSupport)
                }
                do {
                    try FileManager.default.createDirectory(
                        at: rootURL, withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700])
                } catch {
                    say("\(name): Kontoverzeichnis konnte nicht angelegt werden.", for: provider)
                    return nil
                }
                rootPath = rootURL.path
                origin = .createdByAISM
            }
        case .unsupported:
            return nil
        }
        let record = AccountInstanceRecord(
            instance: instance, label: cleanLabel, rootPath: rootPath, origin: origin)
        guard record.isConsistentWithCatalog, !record.collidesWithDefaultRoot(home: registryHomePath)
        else {
            say("\(name): Kontoverzeichnis ist ungültig oder entspricht dem Standard-Konto.", for: provider)
            return nil
        }
        let existingRecords = currentInstanceRecords()
        let combined = AccountInstanceRegistry(instances: existingRecords + [record])
        let validated = AccountInstanceRegistry.validRecords(of: combined, home: registryHomePath)
        guard validated.contains(where: { $0.instance == instance }) else {
            say("\(name): Dieses Kontoverzeichnis wird bereits verwendet.", for: provider)
            return nil
        }
        if let store = environment.settingsStore,
            !store.setAccountInstances(AccountInstanceRegistry(instances: validated), home: registryHomePath)
        {
            say("\(name): Konto konnte nicht gespeichert werden.", for: provider)
            return nil
        }
        let added = Account(
            descriptor: descriptor, cliSignIn: .unknown, key: .none, quota: .notConnected,
            instance: instance, label: cleanLabel, rootPath: record.rootPath,
            isRootRemovable: record.isRootRemovable(in: managedAppSupport))
        if let lastIndex = accounts.lastIndex(where: { $0.instance.provider == provider }) {
            accounts.insert(added, at: accounts.index(after: lastIndex))
        } else {
            accounts.append(added)
        }
        say("\(added.displayName): Konto hinzugefügt.", for: provider)
        Task { [weak self] in
            guard let self else { return }
            await self.recheck(added, force: false, reads: SecretReads(self.environment.secrets))
        }
        return added
    }

    /// Removes a further account instance (never instance 1): clears its
    /// Keychain items, drops it from the registry, and optionally deletes an
    /// AISM-managed root directory. Adopted roots are never deleted.
    @discardableResult
    public func removeAccountInstance(id: String, removeManagedRoot: Bool = false) -> Bool {
        guard let account = account(id: id), !account.instance.isFirst, !isBusy(id) else {
            return false
        }
        let name = account.displayName
        guard !keychainPromptRefuses(name, for: id) else { return false }
        let descriptor = account.descriptor
        try? environment.secrets.removeSecret(for: Self.keyItem(descriptor, instance: account.instance))
        try? environment.secrets.removeSecret(for: AccountSecretSlot.organizationKey.itemName(for: id))
        try? environment.secrets.removeSecret(for: AccountSecretSlot.organizationTeamID.itemName(for: id))
        loginHandles[id]?.cancel()
        loginHandles[id] = nil
        browserSignIns[id]?.cancel()
        browserSignIns[id] = nil
        clearPerInstanceState(for: id)
        let managedAppSupport = Self.resolvedManagedRootsApplicationSupport(from: environment)
        if removeManagedRoot, account.isRootRemovable, let rootPath = account.rootPath {
            let probe = AccountInstanceRecord(
                instance: account.instance, label: account.label ?? "x",
                rootPath: rootPath, origin: .createdByAISM)
            if probe.isRootRemovable(in: managedAppSupport),
                let attributes = try? FileManager.default.attributesOfItem(atPath: rootPath),
                attributes[.type] as? FileAttributeType == .typeDirectory
            {
                try? FileManager.default.removeItem(atPath: rootPath)
            }
        }
        accounts.removeAll { $0.id == id }
        let remaining = currentInstanceRecords().filter { $0.instance != account.instance }
        _ = environment.settingsStore?.setAccountInstances(
            AccountInstanceRegistry(instances: remaining), home: registryHomePath)
        environment.onAccountsStateChanged()
        say("\(name): Konto entfernt.", for: descriptor.id)
        return true
    }

    private func currentInstanceRecords() -> [AccountInstanceRecord] {
        if let store = environment.settingsStore {
            return store.accountInstances(home: registryHomePath).instances
        }
        return accounts.compactMap { account -> AccountInstanceRecord? in
            guard !account.instance.isFirst, let label = account.label else { return nil }
            let origin: AccountInstanceRecord.Origin =
                account.isRootRemovable || account.rootPath == nil ? .createdByAISM : .adopted
            return AccountInstanceRecord(
                instance: account.instance, label: label,
                rootPath: account.rootPath, origin: origin)
        }
    }

    private func clearPerInstanceState(for id: String) {
        revision[id] = nil
        organizationRevision[id] = nil
        lastBalanceFetch[id] = nil
        lastOrganizationFetch[id] = nil
        lastCodexLiveAttemptByID[id] = nil
        lastCodexLivePlanByID[id] = nil
        codexSignInModifiedAtByID[id] = nil
        codexLogOwners[id] = nil
        lastClaudeLiveAttemptByID[id] = nil
        lastMuseLiveAttemptByID[id] = nil
        lastAntigravityLiveAttemptByID[id] = nil
        antigravitySignInSeenAtByID[id] = nil
        claudeNoLimitAtByID[id] = nil
        claudeSignInSeenAtByID[id] = nil
        claudeSignInSeenByID[id] = nil
        claudeSignInSeenMethodByID[id] = nil
        claudeCheckedMethodByID[id] = nil
        actionMessages[id] = nil
        balanceBaselines.reset(id)
    }

    /// Environment variable overlay isolating an added sign-in instance
    /// (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GROK_HOME`, `MIMOCODE_HOME`).
    /// Empty for instance 1 and for key-only instances.
    public func rootEnvironmentOverlay(for account: Account) -> [String: String] {
        guard !account.instance.isFirst,
            let rootPath = account.rootPath,
            let variable = account.descriptor.instanceSupport.rootVariable
        else { return [:] }
        return [variable: rootPath]
    }

    /// Resolves a catalog credential path (e.g. `".grok/auth.json"`,
    /// `".codex/auth.json"`) under an added instance's root directory.
    /// For `.direct` layout (`$GROK_HOME/auth.json`, `$CODEX_HOME/auth.json`),
    /// strips the leading dot-directory component.
    public static func resolvedCredentialPath(
        relativePath: String, rootPath: String, layout: UsageAccountRootLayout
    ) -> String {
        let base = URL(fileURLWithPath: rootPath, isDirectory: true)
        switch layout {
        case .homeShaped:
            return base.appendingPathComponent(relativePath).path
        case .direct:
            let parts = relativePath.split(
                separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
            let tail = parts.count > 1 ? String(parts[1]) : relativePath
            return base.appendingPathComponent(tail).path
        }
    }

    private func credentialExists(relativePath: String, for account: Account) -> Bool {
        if !account.instance.isFirst, let rootPath = account.rootPath,
            case .signInRoot(_, let layout) = account.descriptor.instanceSupport
        {
            let full = Self.resolvedCredentialPath(
                relativePath: relativePath, rootPath: rootPath, layout: layout)
            if let custom = environment.fileExistsAtPath { return custom(full) }
            return FileManager.default.fileExists(atPath: full)
        }
        return environment.homeFileExists(relativePath)
    }

    private func credentialFingerprint(relativePath: String, for account: Account) -> String? {
        if !account.instance.isFirst, let rootPath = account.rootPath,
            case .signInRoot(_, let layout) = account.descriptor.instanceSupport
        {
            let full = Self.resolvedCredentialPath(
                relativePath: relativePath, rootPath: rootPath, layout: layout)
            if let custom = environment.fileFingerprintAtPath { return custom(full) }
            return FileManager.default.fileExists(atPath: full) ? "present" : nil
        }
        return environment.homeFileFingerprint(relativePath)
    }

    private func credentialModified(relativePath: String, for account: Account) -> Date? {
        if !account.instance.isFirst, let rootPath = account.rootPath,
            case .signInRoot(_, let layout) = account.descriptor.instanceSupport
        {
            let full = Self.resolvedCredentialPath(
                relativePath: relativePath, rootPath: rootPath, layout: layout)
            if let custom = environment.fileModifiedAtPath { return custom(full) }
            return (try? FileManager.default.attributesOfItem(atPath: full))?[.modificationDate] as? Date
        }
        return environment.homeFileModified(relativePath)
    }

    private func makeCodexLogsOnce(for account: Account) -> CodexLogsOnce {
        let load: @Sendable () -> CodexQuotaFile.Report
        if !account.instance.isFirst, let rootPath = account.rootPath {
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            if let custom = environment.codexLogsAtRoot {
                load = { custom(rootURL) }
            } else {
                load = { CodexQuotaFile.report(codexHome: rootURL) }
            }
        } else {
            load = environment.codexLogs
        }
        return CodexLogsOnce(load: load) { self.codexOwner(account) }
    }

    private func codexOwner(_ account: Account) -> CodexLogOwner {
        CodexLogOwner(
            fingerprint: credentialFingerprint(relativePath: Self.codexCredentialPath, for: account),
            modified: credentialModified(relativePath: Self.codexCredentialPath, for: account))
    }

    /// A restored profile can carry an older or identical modification date.
    /// After a rotation, local samples must postdate the observed change.
    private func codexLocalBoundary(_ account: Account) -> Date? {
        let id = account.id
        let current = codexOwner(account)
        if let prior = codexLogOwners[id], prior != current {
            lastCodexLivePlanByID[id] = nil
            codexSignInModifiedAtByID[id] = current.modified.map { max($0, environment.now()) }
            // Invalidate the previous account even if its file disappeared.
            // A stable live read can still supply the new account immediately.
            if case .current = self.account(id: id)?.quota {
                apply(.noRecentValue, to: id)
            }
        } else if codexSignInModifiedAtByID[id] == nil {
            codexSignInModifiedAtByID[id] = current.modified
        }
        codexLogOwners[id] = current
        return codexSignInModifiedAtByID[id]
    }

    /// One pass over one account: a new revision, the sign-in check, the
    /// provider facts and the quota. Each result is dropped when a newer pass
    /// for the same account started meanwhile. Returns the sign-in state the
    /// check found, current or not, for the caller's message.
    @discardableResult
    private func recheck(
        _ account: Account, force: Bool, reads: SecretReads
    ) async -> AccountSignInState {
        // Inside a pass this never waits: no prompt opens while one runs.
        await beginKeychainReads()
        defer { endKeychainReads() }
        let id = account.id
        guard self.account(id: id) != nil else { return .unknown }
        let descriptor = account.descriptor
        let revision = bump(id)
        let organizationRevision = bumpOrganization(id)
        let logs = makeCodexLogsOnce(for: account)
        let key = readKey(account, reads: reads)
        let signIn = await checkSignIn(account, key: key, logs: logs)
        guard isCurrent(id, revision), self.account(id: id) != nil else { return signIn }
        // Only a current pass may forget the live plan, and only when Codex
        // is signed out or gone: a superseded status check must not wipe
        // what a newer pass learned, and a failed check proves nothing.
        if descriptor.signInCheck == .codexLoginStatus,
            signIn == .signedOut || signIn == .clientMissing
        {
            lastCodexLivePlanByID[id] = nil
            codexSignInModifiedAtByID[id] = nil
        }
        if descriptor.signInCheck == .claudeAuthStatus,
            signIn == .signedOut || signIn == .clientMissing
        {
            claudeNoLimitAtByID[id] = nil
        }
        if descriptor.signInCheck == .claudeAuthStatus {
            noteClaudeSignIn(signIn, method: claudeCheckedMethodByID[id] ?? .none, id: id)
        }
        update(id) {
            $0.cliSignIn = signIn
            $0.key = key
        }
        let facts =
            account.instance.isFirst
            ? descriptor.clientProviderID.flatMap { environment.providerFacts($0) }
            : nil
        update(id) { $0.providerFacts = facts }
        let quota = await readQuota(
            account, cliSignIn: signIn, key: key, force: force, revision: revision,
            reads: reads, logs: logs)
        guard isCurrent(id, revision), self.account(id: id) != nil else { return signIn }
        if let quota { apply(quota, to: id) }
        updateConsumption(id)
        await readOrganization(
            account, force: force, revision: organizationRevision, reads: reads)
        // The live read may have brought a newer plan than the logs had when
        // the sign-in was checked.
        if descriptor.signInCheck == .codexLoginStatus,
            isCurrent(id, revision),
            let relabeled = await codexRelabeled(signIn, for: account, logs: logs),
            isCurrent(id, revision), relabeled != signIn
        {
            update(id) { $0.cliSignIn = relabeled }
            return relabeled
        }
        return signIn
    }

    private func bump(_ id: String) -> Int {
        let next = (revision[id] ?? 0) + 1
        revision[id] = next
        return next
    }

    private func isCurrent(_ id: String, _ revision: Int) -> Bool {
        self.revision[id] == revision
    }

    private func bumpOrganization(_ id: String) -> Int {
        let next = (organizationRevision[id] ?? 0) + 1
        organizationRevision[id] = next
        return next
    }

    private func isCurrentOrganization(_ id: String, _ revision: Int) -> Bool {
        organizationRevision[id] == revision
    }

    // MARK: Sign-in

    /// Whether the sign-in method of this account can start right now: a
    /// background or Terminal login whose program is installed. The key
    /// method is separate and needs no program.
    public func canSignIn(_ id: String) -> Bool {
        guard let account = account(id: id),
            let command = account.descriptor.signInCapability.command
        else { return false }
        return environment.executablePath(command) != nil
    }

    /// Opens a visible Terminal running the client of a `terminalCLI`
    /// account, where the user signs in with the documented instruction.
    /// Only the executable path leaves AISM; the result is checked on the
    /// next refresh where the catalog documents a check, and reads
    /// "Anmeldung nicht prüfbar" otherwise. Returns false when nothing opened.
    @discardableResult
    public func startTerminalSignIn(_ id: String) async -> Bool {
        guard let account = account(id: id),
            case .terminalCLI(let command, let instruction, _) = account.descriptor.signInCapability,
            !isBusy(id)
        else { return false }
        let descriptor = account.descriptor
        let name = account.displayName
        guard let path = environment.executablePath(command) else {
            say("\(name): Programm „\(command)“ nicht gefunden.", for: id)
            return false
        }
        terminalSigningIn.insert(id)
        defer { terminalSigningIn.remove(id) }
        // `open -a Terminal` runs a file without arguments: a route whose
        // login is a subcommand (`muse login`, `vibe --setup`) gets a
        // Terminal window and the command to type; a TUI route runs the
        // program and the user types the instruction inside it.
        let runsProgram = descriptor.terminalSignInCommand.isEmpty
        guard await environment.openTerminal(path, command, runsProgram) else {
            say("\(name): Terminal konnte nicht geöffnet werden.", for: id)
            return false
        }
        say(
            Self.terminalSignInMessage(
                name: name, command: command, instruction: instruction, runsProgram: runsProgram),
            for: id)
        return true
    }

    /// What the sheet says once the Terminal window is open.
    public static func terminalSignInMessage(
        name: String, command: String, instruction: String, runsProgram: Bool = true
    ) -> String {
        runsProgram
            ? "\(name): Im Terminal läuft „\(command)“. Dort anmelden: \(instruction)"
            : "\(name): Terminal ist offen. Dort eingeben: \(instruction)"
    }

    // MARK: Key-page sign-in (ADR-021 amendment 2026-10-24, route c)

    /// Whether the row's "Anmelden" of an `apiKeyPage` account can start.
    public func canSignInWithKeyPage(_ id: String) -> Bool {
        guard let account = account(id: id),
            case .apiKeyPage = account.descriptor.signInCapability
        else { return false }
        return !isBusy(id)
    }

    /// Opens the provider's official API-key page in the browser; the user
    /// creates a key there and pastes it into the sheet, which stores it
    /// like any typed key. Only a documented https page opens (the catalog
    /// host allowlist), AISM requests nothing, and the settings stay put so
    /// the key can be pasted. Returns false when nothing opened.
    @discardableResult
    public func startKeyPageSignIn(_ id: String) -> Bool {
        guard canSignInWithKeyPage(id), let account = account(id: id),
            case .apiKeyPage(let url, let kind) = account.descriptor.signInCapability
        else { return false }
        let name = account.displayName
        guard UsageAccountCatalog.isDocumentedSignInPage(url) else {
            say("\(name): Anmeldeseite ist nicht freigegeben.", for: id)
            return false
        }
        if SignInFocusPolicy.yieldsActivation(for: account.descriptor.signInCapability) {
            environment.yieldActivation()
        }
        guard environment.openSignInPage(url) else {
            say("\(name): Browser konnte nicht geöffnet werden.", for: id)
            return false
        }
        say(Self.keyPageSignInMessage(name: name, kind: kind), for: id)
        return true
    }

    /// What the sheet says once the page is open: a key page takes the key
    /// there; a guide only names where the key is created.
    public static func keyPageSignInMessage(name: String, kind: UsageAccountKeyPageKind = .keyPage) -> String {
        switch kind {
        case .keyPage: return "\(name): Schlüssel auf der geöffneten Seite erstellen und hier einfügen."
        case .guide: return "\(name): Die Anleitung nennt, wo der Schlüssel entsteht. Ihn dort erstellen und hier einfügen."
        }
    }

    /// Starts the provider's own login in the background. The CLI opens the
    /// provider's sign-in page in the browser; when it ends, the account is
    /// checked again and the result named. No Terminal window appears.
    /// `console` runs the client's API-billing variant of the same login
    /// (`claude auth login --console`) where the catalog documents one.
    public func startCLISignIn(_ id: String, console: Bool = false) {
        guard let account = account(id: id),
            case .backgroundCLI(let command, let loginArguments, _) = account.descriptor.signInCapability
        else { return }
        let descriptor = account.descriptor
        var arguments = loginArguments
        if console {
            guard let consoleArguments = descriptor.consoleSignInArguments else { return }
            arguments = consoleArguments
        }
        guard !isBusy(id) else { return }
        let name = account.displayName
        guard let path = environment.executablePath(command) else {
            say("\(name): Programm „\(command)“ nicht gefunden.", for: id)
            return
        }
        // The provider's CLI opens the browser a moment after it starts. While
        // AISM is still the active app, the settings window can stay in front
        // of that page, so step back first (and never re-activate afterwards).
        let handsOffToBrowser = SignInFocusPolicy.hidesSettings(for: descriptor.signInCapability)
        if handsOffToBrowser {
            environment.hideSettings()
            environment.yieldActivation()
        }
        // A credential file left by an earlier login proves nothing about this
        // one: remember what it looked like before the CLI runs.
        var credentialPath: String?
        if case .credentialFilePresent(let relativePath) = descriptor.signInCheck {
            credentialPath = relativePath
        }
        let before = credentialPath.flatMap { credentialFingerprint(relativePath: $0, for: account) }
        let handle = CLILoginRunner.Handle()
        let overlay = rootEnvironmentOverlay(for: account)
        loginHandles[id] = handle
        signingIn.insert(id)
        say("\(name): Anmeldung im Browser abschließen.", for: id)
        Task { [weak self] in
            guard let self else { return }
            let outcome: CLILoginRunner.Outcome
            if !overlay.isEmpty, let runWithEnv = self.environment.runLoginWithEnvironment {
                outcome = await runWithEnv(path, arguments, command, overlay, handle)
            } else {
                outcome = await self.environment.runLogin(path, arguments, command, handle)
            }
            self.loginHandles[id] = nil
            self.signingIn.remove(id)
            // Finished, failed, timed out or cancelled: the window comes back,
            // without taking the foreground.
            if handsOffToBrowser, SignInFocusPolicy.restoresSettingsWhenSignInEnds {
                self.environment.restoreSettings()
            }
            let currentAccount = self.account(id: id) ?? account
            let signIn = await self.recheck(
                currentAccount, force: true, reads: SecretReads(self.environment.secrets))
            let evidence: LoginEvidence
            if let credentialPath {
                evidence = Self.fileEvidence(
                    outcome: outcome, before: before,
                    after: self.credentialFingerprint(relativePath: credentialPath, for: currentAccount))
            } else {
                evidence = signIn.isConnected ? .verified : .none
            }
            self.say(
                Self.loginMessage(
                    name: name, outcome: outcome, evidence: evidence), for: id)
        }
    }

    /// Whether the detail sheet can offer "Abmelden": the provider documents a
    /// non-interactive logout, the account is connected, its program is there
    /// and no sign-in or sign-out of it is running.
    public func canSignOut(_ id: String) -> Bool {
        guard let account = account(id: id),
            account.descriptor.signOut != nil,
            let command = account.descriptor.signInCapability.command,
            account.cliSignIn.isConnected,
            !isBusy(id)
        else { return false }
        return environment.executablePath(command) != nil
    }

    /// Runs the provider's own logout (never a file deletion by AISM), then
    /// checks the account again and names what the check found.
    public func startCLISignOut(_ id: String) {
        guard canSignOut(id), let account = account(id: id),
            let arguments = account.descriptor.signOut,
            let command = account.descriptor.signInCapability.command,
            let path = environment.executablePath(command)
        else { return }
        let name = account.displayName
        let overlay = rootEnvironmentOverlay(for: account)
        signingOut.insert(id)
        say("\(name): Abmelden läuft …", for: id)
        Task { [weak self] in
            guard let self else { return }
            let outcome: CLILoginRunner.Outcome
            if !overlay.isEmpty, let runWithEnv = self.environment.runLogoutWithEnvironment {
                outcome = await runWithEnv(path, arguments, command, overlay)
            } else {
                outcome = await self.environment.runLogout(path, arguments, command)
            }
            self.signingOut.remove(id)
            let currentAccount = self.account(id: id) ?? account
            let signIn = await self.recheck(
                currentAccount, force: true, reads: SecretReads(self.environment.secrets))
            let proof: SignOutProof
            if signIn.isConnected {
                proof = .remains
            } else if signIn == .signedOut {
                proof = .gone
            } else {
                proof = .unknown
            }
            self.say(
                Self.signOutMessage(
                    name: name, outcome: outcome, proof: proof,
                    source: account.descriptor.checksCredentialFile ? .credentialFile : .providerStatus),
                for: id)
        }
    }

    /// What the check after a logout found.
    enum SignOutProof: Equatable {
        /// The credential file is gone, or the status command says signed out.
        case gone
        /// The file is still there, or the status command still says signed in.
        case remains
        /// The check itself gave no usable answer.
        case unknown
    }

    enum SignOutSource: Equatable {
        case credentialFile
        case providerStatus
    }

    /// Success is exit 0 AND the proof; anything else says what is left.
    static func signOutMessage(
        name: String, outcome: CLILoginRunner.Outcome, proof: SignOutProof, source: SignOutSource
    ) -> String {
        switch outcome {
        case .launchFailed: return "\(name): Abmelden konnte nicht gestartet werden."
        case .timedOut:
            return "\(name): Abmelden nach \(Int(signOutTimeout)) Sekunden beendet. "
                + "Status nicht bestätigt."
        case .cancelled: return "\(name): Abmelden abgebrochen."
        case .exited(let code):
            switch (code == 0, proof) {
            case (true, .gone): return "\(name): abgemeldet."
            case (true, .remains):
                return source == .credentialFile
                    ? "\(name): Abmelden beendet, die Anmeldedatei ist noch vorhanden "
                        + "(lokal erkannt)."
                    : "\(name): Abmelden beendet, der Anbieter meldet weiterhin eine Anmeldung."
            case (true, .unknown): return "\(name): Abmelden beendet, Status nicht ermittelbar."
            case (false, .gone):
                return "\(name): Abmelden meldete einen Fehler, die Anmeldung ist aber weg."
            case (false, .remains):
                return "\(name): Abmelden fehlgeschlagen. Die Anmeldung besteht weiterhin."
            case (false, .unknown):
                return "\(name): Abmelden fehlgeschlagen. Status nicht ermittelbar."
            }
        }
    }

    /// Called right before a link from the settings opens in the browser.
    /// The window stays hidden until the user reopens the settings: a link has
    /// no end event.
    public func willOpenBrowserLink() {
        environment.hideSettings()
        environment.yieldActivation()
    }

    /// A login, logout or key hand-over of this account is running. The
    /// sheet shows that one action alone while it runs.
    public func isBusy(_ id: String) -> Bool {
        signingIn.contains(id) || signingOut.contains(id) || handingOverKey.contains(id)
            || browserSigningIn.contains(id) || terminalSigningIn.contains(id)
    }

    /// Stops a running background login.
    public func cancelCLISignIn(_ id: String) {
        loginHandles[id]?.cancel()
    }

    // MARK: Browser sign-in (ADR-021 amended decision 4)

    /// Whether the sheet offers the browser sign-in: the catalog row of an
    /// `oauthPKCE` account (not a further instance, whose key is entered by
    /// hand), no key stored and nothing of this account running.
    public func canSignInWithBrowser(_ id: String) -> Bool {
        guard let account = account(id: id), account.instance.isFirst,
            account.descriptor.signInCapability == .oauthPKCE,
            account.key == .none
        else { return false }
        return !isBusy(id)
    }

    /// Signs in through OpenRouter's OAuth PKCE flow: a loopback listener
    /// for one callback, the authorization page in the browser, the code
    /// exchanged for a key, and that key stored and checked like a key the
    /// user typed. Returns true once a key is stored.
    @discardableResult
    public func signInWithBrowser(for id: String) async -> Bool {
        guard canSignInWithBrowser(id), let account = account(id: id) else {
            return false
        }
        let name = account.displayName
        let flow = OpenRouterPKCE.Flow()
        // From here "Abbrechen", a stored typed key or the last closed
        // surface ends the flow, whichever step it is in.
        let pending = BrowserSignIn()
        browserSignIns[id] = pending
        browserSigningIn.insert(id)
        func end() {
            if browserSignIns[id] === pending { browserSignIns[id] = nil }
            browserSigningIn.remove(id)
        }
        // A key stored meanwhile ended the flow; its own message, or a
        // later one about that key, stays.
        func endSaying(_ message: String) -> Bool {
            end()
            if !pending.superseded, self.account(id: id)?.key == AccountKeyState.none { say(message, for: id) }
            return false
        }
        let cancelled = Self.browserSignInMessage(name: name, result: .cancelled)
        let started = await environment.startOAuthListener(flow.state)
        guard !pending.cancelled else {
            started?.cancel()
            return endSaying(cancelled)
        }
        guard let handle = started else {
            return endSaying("\(name): Anmeldung konnte nicht gestartet werden.")
        }
        guard environment.openOpenRouterSignIn(handle.port, flow.challenge, flow.state) else {
            handle.cancel()
            return endSaying("\(name): Anmeldung konnte nicht gestartet werden.")
        }
        pending.handle = handle
        say("\(name): Anmeldung im Browser abschließen.", for: id)
        let result = await handle.result()
        pending.handle = nil
        guard case .code(let code) = result else {
            return endSaying(Self.browserSignInMessage(name: name, result: result))
        }
        // A cancel can land after the listener took the code and before
        // this resumes; the listener ignores it, so the flow checks itself.
        guard !pending.cancelled else { return endSaying(cancelled) }
        let key = await environment.fetcher.exchangeOpenRouterCode(code: code, verifier: flow.verifier)
        // A flow ended during the exchange drops the issued key, and a key
        // typed meanwhile is never overwritten by it.
        guard !pending.cancelled else {
            return endSaying(
                key == nil
                    ? cancelled
                    : "\(name): Anmeldung abgebrochen. \(name) hat bereits einen Schlüssel ausgegeben, "
                        + "AISM hat ihn nicht gespeichert.")
        }
        guard let key else {
            // Nil covers a refused code as well as a local failure, so the
            // message blames neither side.
            return endSaying(
                "\(name): Anmeldung fehlgeschlagen. Schlüssel konnte nicht abgerufen werden. Erneut versuchen.")
        }
        end()
        guard self.account(id: id)?.key == AccountKeyState.none else { return false }
        return await saveAPIKey(key, for: id)
    }

    /// Ends a pending browser sign-in at any step; a waiting listener closes.
    public func cancelBrowserSignIn(_ id: String) {
        browserSignIns[id]?.cancel()
    }

    /// One pending browser sign-in. It is marked cancelled at any step; the
    /// listener handle exists only while the browser waits.
    @MainActor
    private final class BrowserSignIn {
        var handle: OAuthLoopbackHandle?
        private(set) var cancelled = false
        /// Ended by a stored typed key: the flow ends silently.
        private(set) var superseded = false

        func cancel(superseded: Bool = false) {
            cancelled = true
            if superseded { self.superseded = true }
            handle?.cancel()
        }
    }

    /// What the sheet says when a browser sign-in ends without a code.
    static func browserSignInMessage(name: String, result: OAuthLoopbackResult) -> String {
        switch result {
        case .code: return "\(name): Anmeldung im Browser abgeschlossen."
        case .cancelled: return "\(name): Anmeldung abgebrochen."
        case .expired: return "\(name): Anmeldung nach 10 Minuten beendet. Erneut versuchen."
        case .failed(.wrongRequest), .failed(.requestTooLarge):
            return "\(name): Anmeldung fehlgeschlagen. Die Rückmeldung aus dem Browser gehört nicht "
                + "zu dieser Anmeldung. Erneut versuchen."
        case .failed(.listenerFailed), .failed(.incompleteRequest):
            return "\(name): Anmeldung fehlgeschlagen. Erneut versuchen."
        }
    }

    /// What proves the login. A status command is evidence by itself; a
    /// credential file only when this run created or changed it.
    enum LoginEvidence: Equatable {
        /// The provider's status command reports a signed-in account.
        case verified
        /// The CLI exited 0 and the credential file is new or changed.
        case newCredential
        /// The CLI exited 0, but the credential file is the one from before.
        case unchangedCredential
        case none
    }

    static func fileEvidence(
        outcome: CLILoginRunner.Outcome, before: String?, after: String?
    ) -> LoginEvidence {
        guard case .exited(0) = outcome, let after else { return .none }
        return before == after ? .unchangedCredential : .newCredential
    }

    static func loginMessage(
        name: String, outcome: CLILoginRunner.Outcome, signedIn: Bool
    ) -> String {
        loginMessage(name: name, outcome: outcome, evidence: signedIn ? .verified : .none)
    }

    static func loginMessage(
        name: String, outcome: CLILoginRunner.Outcome, evidence: LoginEvidence
    ) -> String {
        // Explicit cancellation always wins over a pre-existing sign-in (D-06).
        if outcome == .cancelled {
            return "\(name): Anmeldung abgebrochen."
        }
        switch evidence {
        case .verified: return "\(name): angemeldet."
        // A rewritten file after exit 0 is still no verified login (ADR-021 §2).
        case .newCredential: return "\(name): Neue Anmeldung lokal erkannt."
        case .unchangedCredential:
            return "\(name): Anmeldung beendet, keine neue Anmeldung erkannt. "
                + "Die vorhandene Anmeldung bleibt (lokal erkannt)."
        case .none: break
        }
        switch outcome {
        case .cancelled: return "\(name): Anmeldung abgebrochen."
        case .timedOut: return "\(name): Anmeldung nach 10 Minuten beendet. Erneut versuchen."
        case .launchFailed: return "\(name): Anmeldung konnte nicht gestartet werden."
        case .exited(let code) where code != 0:
            // Surface non-zero CLI failures without exposing raw terminal output (D-03).
            return "\(name): Anmeldung fehlgeschlagen (Exit-Code \(code))."
        case .exited: return "\(name): Anmeldung nicht abgeschlossen."
        }
    }

    /// One line under the sign-in button of an account that takes a CLI login.
    /// Only for credential-file accounts: a status-command account is checked
    /// by its provider, not by a new file.
    public static func signInHint(connected: Bool, checksCredentialFile: Bool) -> String? {
        connected && checksCredentialFile
            ? "Das Programm des Anbieters öffnet seine eigene Anmeldung im Browser. "
                + "AISM prüft danach nur, ob eine neue Anmeldung angekommen ist."
            : nil
    }

    /// Stores an API key in the Keychain item of the account's key method
    /// and, for a `verifiedBy` key, fetches the balance with it. A
    /// `storedOnly` or handed-over key is stored and not sent.
    @discardableResult
    public func saveAPIKey(_ key: String, for id: String) async -> Bool {
        guard let account = account(id: id) else { return false }
        let descriptor = account.descriptor
        let name = account.displayName
        await beginKeychainSave(name, for: id)
        defer { endKeychainReads() }
        do {
            try environment.secrets.setSecret(key, for: Self.keyItem(descriptor, instance: account.instance))
        } catch {
            say("\(name): Schlüssel ungültig oder nicht speicherbar.", for: id)
            return false
        }
        // A stored typed key ends a pending browser sign-in (whose own save
        // runs after the flow is gone).
        browserSignIns[id]?.cancel(superseded: true)
        let revision = bump(id)
        lastBalanceFetch[id] = nil
        // A new key may belong to another account: its balance starts over.
        balanceBaselines.reset(id)
        update(id) { $0.key = .stored }
        let currentAccount = self.account(id: id) ?? account
        let cliSignIn = currentAccount.cliSignIn
        let quota = await readQuota(
            currentAccount, cliSignIn: cliSignIn, key: .stored, force: true, revision: revision,
            reads: SecretReads(environment.secrets))
        guard isCurrent(id, revision) else { return true }
        if let quota { apply(quota, to: id) }
        updateConsumption(id)
        switch self.account(id: id)?.quota {
        case .unauthorized:
            say("\(name): Schlüssel gespeichert, vom Anbieter abgelehnt.", for: id)
        case .failed:
            say("\(name): Schlüssel gespeichert. Abruf fehlgeschlagen.", for: id)
        case .unavailable:
            say("\(name): Schlüssel gespeichert. Kontingent derzeit nicht verfügbar.", for: id)
        default:
            say("\(name): Schlüssel gespeichert.", for: id)
        }
        return true
    }

    /// Deletes only AISM's Keychain item of the account's key method.
    public func removeAPIKey(for id: String) {
        guard let account = account(id: id),
            !keychainPromptRefuses(account.displayName, for: id)
        else { return }
        let descriptor = account.descriptor
        let name = account.displayName
        do {
            try environment.secrets.removeSecret(for: Self.keyItem(descriptor, instance: account.instance))
            // Only a removal that happened supersedes the fetch in flight; a
            // failed one leaves the key, so that fetch stays valid.
            _ = bump(id)
            lastBalanceFetch[id] = nil
            balanceBaselines.reset(id)
            var cliSignIn = self.account(id: id)?.cliSignIn ?? .unknown
            // Only when the client itself is missing, name a discontinued
            // login's cache again. An installed client keeps `.notCheckable`.
            if cliSignIn == .clientMissing, let legacy = legacySignIn(account) {
                cliSignIn = legacy
            }
            update(id) {
                $0.cliSignIn = cliSignIn
                $0.key = .none
                let keepsQuota =
                    !Self.sendsKeyToQuotaSource($0.descriptor)
                    && (Account.combined(cliSignIn: cliSignIn, key: .none).isConnected
                        || cliSignIn == .checkFailed)
                $0.quota = keepsQuota ? $0.quota : .notConnected
                $0.consumption = nil
            }
            say("\(name): Schlüssel entfernt.", for: id)
        } catch {
            say("\(name): Schlüssel konnte nicht entfernt werden.", for: id)
        }
    }

    // MARK: Key hand-over (ADR-021 amendment 2026-10-09, A1)

    /// The user's explicit confirmation that the stored key replaces the
    /// client's own sign-in of that root. Without this value no path hands
    /// a key over; the dialog that produces it is P7b.
    public enum KeyHandOverConfirmation: Equatable, Sendable {
        case userConfirmedReplacingClientSignIn
    }

    /// Whether the account documents a client command that takes the key
    /// and could run it now: a stored key, the program installed, nothing
    /// else of this account running.
    public func canHandKeyToClient(_ id: String) -> Bool {
        guard let account = account(id: id),
            case .handedToClient(let command, _) = account.descriptor.keyCapability,
            account.key == .stored,
            !isBusy(id)
        else { return false }
        return environment.executablePath(command) != nil
    }

    /// Hands the stored key to the client on its standard input (`codex
    /// login --with-api-key`). The key never appears in arguments,
    /// environment or logs; the client's own status check names the
    /// result. Returns false when nothing ran.
    @discardableResult
    public func handKeyToClient(
        _ id: String, confirmation: KeyHandOverConfirmation
    ) async -> Bool {
        guard confirmation == .userConfirmedReplacingClientSignIn,
            let account = account(id: id),
            case .handedToClient(let command, let arguments) = account.descriptor.keyCapability,
            !isBusy(id)
        else { return false }
        let descriptor = account.descriptor
        let name = account.displayName
        guard let path = environment.executablePath(command) else {
            say("\(name): Programm „\(command)“ nicht gefunden.", for: id)
            return false
        }
        // Counted only for the read: the hand-over itself may run for a
        // while and must not hold a prompt back meanwhile.
        await beginKeychainSave(name, for: id)
        let stored = environment.secrets.read(
            Self.keyItem(descriptor, instance: account.instance), policy: .noninteractive)
        endKeychainReads()
        guard !isBusy(id) else { return false }
        let key: String
        switch stored {
        case .value(let value): key = value
        case .missing:
            say("\(name): Kein Schlüssel gespeichert.", for: id)
            return false
        case .inaccessible:
            say("\(name): Zugriff nicht erlaubt. Der Schlüssel wurde nicht übergeben.", for: id)
            return false
        case .failed:
            say("\(name): Schlüsselbund konnte nicht gelesen werden.", for: id)
            return false
        }
        let overlay = rootEnvironmentOverlay(for: account)
        handingOverKey.insert(id)
        say("\(name): Schlüssel wird an \(command) übergeben …", for: id)
        let outcome: CLILoginRunner.Outcome
        if !overlay.isEmpty, let runWithEnv = environment.runKeyHandOverWithEnvironment {
            outcome = await runWithEnv(path, arguments, Data((key + "\n").utf8), overlay)
        } else {
            outcome = await environment.runKeyHandOver(path, arguments, Data((key + "\n").utf8))
        }
        handingOverKey.remove(id)
        let currentAccount = self.account(id: id) ?? account
        let signIn = await recheck(currentAccount, force: true, reads: SecretReads(environment.secrets))
        say(
            Self.handOverMessage(
                name: name, outcome: outcome,
                signedIn: {
                    if case .signedIn = signIn { return true }; return false
                }()), for: id)
        return true
    }

    static func handOverMessage(
        name: String, outcome: CLILoginRunner.Outcome, signedIn: Bool
    ) -> String {
        if signedIn { return "\(name): Schlüssel übergeben, angemeldet." }
        switch outcome {
        case .exited(0): return "\(name): Schlüssel übergeben, Anmeldung nicht bestätigt."
        case .exited: return "\(name): Das Programm hat den Schlüssel nicht angenommen."
        case .timedOut: return "\(name): Übergabe nach Zeitablauf beendet."
        case .cancelled: return "\(name): Übergabe abgebrochen."
        case .launchFailed: return "\(name): Übergabe konnte nicht gestartet werden."
        }
    }

    // MARK: Keychain authorization (plan P2)

    /// The only path that may show the Keychain's own authorization prompt:
    /// the user's explicit „Zugriff erlauben …“. Reads each slot of the
    /// account that read „Zugriff nicht erlaubt“ once, interactively, then
    /// rechecks the account with those results instead of reading again. A
    /// declined or cancelled prompt writes and deletes nothing: the item
    /// stays as it is and the state stays „Zugriff nicht erlaubt“.
    public func authorizeKeychainAccess(for id: String) async {
        guard let account = account(id: id),
            !authorizingKeychain.contains(id)
        else { return }
        let descriptor = account.descriptor
        let name = account.displayName
        // The read waits off the main actor, so the button stays clickable
        // while the prompt is open; a repeat click must not queue a second one.
        authorizingKeychain.insert(id)
        defer { authorizingKeychain.remove(id) }
        var slots: [AccountSecretSlot] = []
        if account.key == .inaccessible { slots.append(Self.keySlot(descriptor)) }
        if account.organization == .inaccessible, let source = descriptor.organizationSource {
            slots.append(.organizationKey)
            if source.needsTeamID { slots.append(.organizationTeamID) }
        }
        guard !slots.isEmpty else { return }
        if keychainReaders > 0 {
            say("\(name): Wartet auf die laufende Prüfung …", for: id)
        }
        await openKeychainPrompt()
        let reads = SecretReads(environment.secrets)
        var results: [AccountSecretRead] = []
        var resaveFailed = false
        var resaveLost = false
        for slot in slots {
            let item = slot.itemName(for: id)
            let read = await Self.readInteractively(item, from: environment.secrets)
            if case .value(let secret) = read {
                // Re-save under the current bundle's signature before releasing
                // the prompt gate so the focus-return noninteractive refresh
                // succeeds even when the user clicked "Allow" once (2026-11-25).
                switch await Self.resaveAuthorizedSecret(secret, for: item, in: environment.secrets) {
                case .saved:
                    reads.seed(item, read)
                case .failedIntact:
                    resaveFailed = true
                    reads.seed(item, read)
                case .lost:
                    resaveLost = true
                    reads.seed(item, .missing)
                }
            } else {
                reads.seed(item, read)
            }
            results.append(read)
        }
        closeKeychainPrompt()
        let currentAccount = self.account(id: id) ?? account
        await recheck(currentAccount, force: true, reads: reads)
        if results.contains(.inaccessible) {
            say("\(name): Zugriff nicht erlaubt. Der Schlüssel bleibt unverändert.", for: id)
        } else if results.contains(where: {
            if case .failed = $0 { return true }; return false
        }) {
            say("\(name): Schlüsselbund konnte nicht gelesen werden.", for: id)
        } else if results.contains(.missing) {
            // Removed elsewhere since the last pass: nothing was allowed.
            say("\(name): Der Schlüssel ist nicht mehr vorhanden.", for: id)
        } else if resaveLost {
            say("\(name): Der Schlüssel konnte nicht gespeichert werden; bitte erneut eingeben.", for: id)
        } else if resaveFailed {
            say("\(name): Zugriff einmalig erlaubt; dauerhafte Übernahme fehlgeschlagen.", for: id)
        } else {
            say("\(name): Zugriff erlaubt.", for: id)
        }
    }

    /// The interactive read blocks until the user answers the system's
    /// prompt, which can take minutes. It runs off the main actor so the menu
    /// bar, the panel and navigation stay responsive meanwhile. It holds the
    /// store's lock throughout, so the caller keeps every other Keychain call
    /// of this model away until it returns (`openKeychainPrompts`).
    nonisolated private static func readInteractively(
        _ item: String, from secrets: AccountSecretStore
    ) async -> AccountSecretRead {
        await Task.detached(priority: .userInitiated) {
            secrets.read(item, policy: .interactive)
        }.value
    }

    private enum ResaveOutcome: Sendable { case saved, failedIntact, lost }

    nonisolated private static func resaveAuthorizedSecret(
        _ secret: String, for item: String, in secrets: AccountSecretStore
    ) async -> ResaveOutcome {
        await Task.detached(priority: .userInitiated) {
            do {
                try secrets.setSecret(secret, for: item)
                return .saved
            } catch {
                // If delete succeeded before add failed, retry once with the
                // secret still in memory; if the item stays missing, report `.lost`.
                if case .missing = secrets.read(item, policy: .noninteractive) {
                    if (try? secrets.setSecret(secret, for: item)) != nil { return .saved }
                    return .lost
                }
                return .failedIntact
            }
        }.value
    }

    // MARK: Organization method (ADR-021 amendment, P4)

    /// Stores the organization's admin or management key in its own Keychain
    /// slot (and xAI's team id in a second one) and reads the figure with it
    /// right away. Only accounts with a documented organization source
    /// accept one. The default method's sign-in and quota stay untouched,
    /// whatever the endpoint answers.
    @discardableResult
    public func saveOrganizationKey(_ key: String, teamID: String? = nil, for id: String) async -> Bool {
        guard let account = account(id: id),
            let source = account.descriptor.organizationSource
        else { return false }
        let name = account.displayName
        var team: String?
        if source.needsTeamID {
            guard let valid = AccountTeamIDValidation.normalized(teamID ?? "") else {
                say("\(name): Team-ID ungültig.", for: id)
                return false
            }
            team = valid
        }
        await beginKeychainSave(name, for: id)
        defer { endKeychainReads() }
        let keyItem = AccountSecretSlot.organizationKey.itemName(for: id)
        let teamItem = AccountSecretSlot.organizationTeamID.itemName(for: id)
        // The team id first: a key is replaced only when nothing else can
        // fail, so a failed save never costs a working key.
        guard AccountKeyValidation.normalized(key) != nil else {
            say("\(name): Admin-Schlüssel ungültig oder nicht speicherbar.", for: id)
            return false
        }
        let previousTeam = team == nil ? nil : environment.secrets.read(teamItem, policy: .noninteractive)
        switch previousTeam {
        case .inaccessible?, .failed?:
            // What cannot be read could not be put back. Without an admin key
            // there is no working pair to protect.
            if case .missing = environment.secrets.read(keyItem, policy: .noninteractive) { break }
            say("\(name): Gespeicherte Team-ID nicht lesbar, nichts geändert.", for: id)
            return false
        default: break
        }
        if let team {
            do {
                try environment.secrets.setSecret(team, for: teamItem)
            } catch {
                say("\(name): Team-ID nicht speicherbar.", for: id)
                return false
            }
        }
        do {
            try environment.secrets.setSecret(key, for: keyItem)
        } catch {
            do {
                switch previousTeam {
                case .value(let value)?: try environment.secrets.setSecret(value, for: teamItem)
                case .missing?: try environment.secrets.removeSecret(for: teamItem)
                default: break
                }
            } catch {
                say("\(name): Nicht gespeichert. Team-ID bitte erneut eingeben.", for: id)
                return false
            }
            say("\(name): Admin-Schlüssel ungültig oder nicht speicherbar.", for: id)
            return false
        }
        let revision = bumpOrganization(id)
        lastOrganizationFetch[id] = nil
        await readOrganization(
            account, force: true, revision: revision, reads: SecretReads(environment.secrets))
        guard isCurrentOrganization(id, revision) else { return true }
        switch self.account(id: id)?.organization {
        case .current:
            say("\(name): Admin-Schlüssel geprüft.", for: id)
        case .unauthorized:
            say("\(name): Admin-Schlüssel gespeichert, vom Anbieter abgelehnt.", for: id)
        case .forbidden:
            say("\(name): Admin-Schlüssel gespeichert, ohne Berechtigung für diese Zahl.", for: id)
        default:
            say("\(name): Admin-Schlüssel gespeichert. Abruf fehlgeschlagen.", for: id)
        }
        return true
    }

    /// Deletes only AISM's Keychain items of the organization method.
    public func removeOrganizationKey(for id: String) {
        guard let account = account(id: id),
            account.descriptor.organizationSource != nil
        else { return }
        let name = account.displayName
        guard !keychainPromptRefuses(name, for: id) else { return }
        do {
            try environment.secrets.removeSecret(for: AccountSecretSlot.organizationKey.itemName(for: id))
            try environment.secrets.removeSecret(for: AccountSecretSlot.organizationTeamID.itemName(for: id))
            _ = bumpOrganization(id)
            lastOrganizationFetch[id] = nil
            update(id) { $0.organization = nil }
            say("\(name): Admin-Schlüssel entfernt.", for: id)
        } catch {
            say("\(name): Admin-Schlüssel konnte nicht entfernt werden.", for: id)
        }
    }

    /// Asks the account's documented organization endpoint with the stored
    /// admin or management key, at most once a minute unless forced. No key
    /// clears the state; a key the Keychain will not hand over without
    /// asking reads „Zugriff nicht erlaubt“; any other Keychain error keeps
    /// the state. A failure releases the throttle like the balance endpoints do.
    private func readOrganization(
        _ account: Account, force: Bool, revision: Int, reads: SecretReads
    ) async {
        guard let source = account.descriptor.organizationSource else { return }
        let id = account.id
        let now = environment.now()
        if !force, let last = lastOrganizationFetch[id],
            now.timeIntervalSince(last) < Self.balanceRefreshInterval,
            self.account(id: id)?.organization != .loading
        {
            return
        }
        let key: String
        switch reads.read(AccountSecretSlot.organizationKey.itemName(for: id)) {
        case .value(let value): key = value
        case .missing:
            update(id) { $0.organization = nil }
            return
        case .inaccessible:
            update(id) { $0.organization = .inaccessible }
            return
        case .failed:
            return
        }
        var teamID: String?
        if source.needsTeamID {
            switch reads.read(AccountSecretSlot.organizationTeamID.itemName(for: id)) {
            case .value(let value): teamID = value
            case .missing: teamID = nil
            case .inaccessible:
                update(id) { $0.organization = .inaccessible }
                return
            case .failed:
                // The key is there: the method stays visible and removable.
                if self.account(id: id)?.organization == nil {
                    update(id) { $0.organization = .failed }
                }
                return
            }
        }
        guard isCurrentOrganization(id, revision) else { return }
        lastOrganizationFetch[id] = now
        update(id) { $0.organization = .loading }
        let fetched = await environment.fetcher.fetchOrganization(
            source, key: key, teamID: teamID, now: now)
        guard isCurrentOrganization(id, revision) else { return }
        let state: AccountOrganizationState
        switch fetched {
        case .reading(let reading): state = .current(reading, observedAt: environment.now())
        case .unauthorized: state = .unauthorized
        case .forbidden: state = .forbidden
        case .failed:
            lastOrganizationFetch[id] = nil
            state = .failed
        }
        update(id) { $0.organization = state }
    }

    private struct CodexLogOwner: Equatable {
        let fingerprint: String?
        let modified: Date?
    }

    /// The plan and quota share one log read per pass. A credential rotation
    /// invalidates both results even when the file timestamp stays unchanged.
    @MainActor
    private final class CodexLogsOnce {
        private let load: @Sendable () -> CodexQuotaFile.Report
        private let owner: () -> CodexLogOwner
        private var cached: (owner: CodexLogOwner, report: CodexQuotaFile.Report)?
        private(set) var invalidated = false

        init(load: @escaping @Sendable () -> CodexQuotaFile.Report, owner: @escaping () -> CodexLogOwner) {
            self.load = load
            self.owner = owner
        }

        func report() async -> CodexQuotaFile.Report {
            let before = owner()
            if let cached {
                if cached.owner != before { invalidated = true }
                return invalidated ? .init() : cached.report
            }
            let loader = load
            let result = await Task.detached(priority: .utility) { loader() }.value
            invalidated = owner() != before
            let report = invalidated ? CodexQuotaFile.Report() : result
            cached = (before, report)
            return report
        }
    }

    /// The Keychain slot of the account's key method (ADR-021 §3 after the
    /// 2026-10-09 amendment): `<id>#key` next to a checkable sign-in, the
    /// bare item everywhere else, as before P7.
    static func keySlot(_ descriptor: UsageAccountDescriptor) -> AccountSecretSlot {
        descriptor.usesDedicatedKeyItem ? .apiKey : .default
    }

    static func keyItem(
        _ descriptor: UsageAccountDescriptor, instance: AccountInstanceID? = nil
    ) -> String {
        keySlot(descriptor).itemName(for: (instance ?? .first(descriptor.id)).rawValue)
    }

    /// The key method: one noninteractive read of the account's key item.
    private func readKey(_ account: Account, reads: SecretReads) -> AccountKeyState {
        switch reads.read(Self.keyItem(account.descriptor, instance: account.instance)) {
        case .value: return .stored
        case .missing: return .none
        // The item is there; never "no key", and never a prompt.
        case .inaccessible: return .inaccessible
        // The read ran and failed: a completed error the rows show as
        // such, not an endless "Wird geprüft".
        case .failed: return .readFailed
        }
    }

    /// The sign-in method: what the client's status command or credential
    /// file says. An installed CLI without a status check reads `.notCheckable`
    /// even if an older discontinued OAuth cache sits on disk (Qwen); only when
    /// the client is missing is that legacy cache named.
    private func checkSignIn(
        _ account: Account, key: AccountKeyState, logs: CodexLogsOnce
    ) async -> AccountSignInState {
        let descriptor = account.descriptor
        switch descriptor.signInCapability {
        case .apiKeyPage, .oauthPKCE:
            return .signedOut
        case .terminalCLI(let command, _, nil):
            if environment.executablePath(command) != nil { return .notCheckable }
            // Without the program, a discontinued login's cache is named only
            // when no key is stored (existence only, never read).
            if key == .none, let legacy = legacySignIn(account) { return legacy }
            return .clientMissing
        case .backgroundCLI(let command, _, let check), .terminalCLI(let command, _, let check?):
            return await runCheck(check, command: command, account: account, logs: logs)
        }
    }

    /// `.legacyCredentialFound` when the account names a discontinued
    /// login's cache and that file exists; asked for existence only.
    private func legacySignIn(_ account: Account) -> AccountSignInState? {
        guard let legacy = account.descriptor.legacyCredentialFile,
            credentialExists(relativePath: legacy, for: account)
        else { return nil }
        return .legacyCredentialFound
    }

    private func runCheck(
        _ check: UsageAccountSignInCheck, command: String, account: Account, logs: CodexLogsOnce
    ) async -> AccountSignInState {
        let id = account.id
        switch check {
        case .storedAPIKey, .storedAPIKeyThenLegacyCredentialFile:
            // The key is its own method; a sign-in has no key check.
            return .notCheckable
        case .credentialFilePresent(let relativePath):
            if credentialExists(relativePath: relativePath, for: account) { return .credentialFound }
            return environment.executablePath(command) == nil ? .clientMissing : .signedOut
        case .claudeAuthStatus:
            // The method moves the F10 gate like the plan does; it is a
            // fixed enum, never the raw field.
            var method = ClaudeAuthMethod.none
            let state = await statusCommand(
                command, arguments: ["auth", "status"], for: account,
                parse: { code, out, _ in
                    let status = AccountCLIStatusParser.claudeStatus(exitCode: code, stdout: out)
                    method = status.method
                    return status.state
                })
            claudeCheckedMethodByID[id] = method
            return state
        case .codexLoginStatus:
            let state = await statusCommand(
                command, arguments: ["login", "status"], for: account,
                parse: AccountCLIStatusParser.codex)
            _ = codexLocalBoundary(account)
            guard state == .signedIn(plan: "ChatGPT") else {
                return state
            }
            let report = await logs.report()
            guard let plan = codexPlanLabel(report, for: account) else {
                return state
            }
            return .signedIn(plan: plan)
        case .mimoWhoami:
            return await statusCommand(
                command, arguments: ["providers", "whoami", "--pure"], for: account,
                parse: AccountCLIStatusParser.mimo)
        case .cursorAgentStatus:
            return await statusCommand(
                command, arguments: ["status"], for: account,
                parse: AccountCLIStatusParser.cursorAgent)
        case .antigravityModels:
            return await statusCommand(
                command, arguments: ["models"], for: account,
                parse: AccountCLIStatusParser.antigravity)
        case .openCodeAuthList:
            return await statusCommand(
                command, arguments: ["auth", "list"], for: account,
                parse: AccountCLIStatusParser.openCodeAuthList)
        }
    }

    /// Local metadata identifies the credential generation.
    static let codexCredentialPath = ".codex/auth.json"

    /// The ChatGPT plan Codex reported last, from its session logs or its
    /// live `account/rateLimits/read` answer, whichever is newer, and only
    /// when Codex reported it after the current sign-in was written: a plan
    /// from before could belong to another account. Never derived; an
    /// unknown plan shows nothing.
    private func codexPlanLabel(_ report: CodexQuotaFile.Report, for account: Account) -> String? {
        guard let signedInAt = codexLocalBoundary(account) else { return nil }
        var newest = report.plan.flatMap { $0.observedAt > signedInAt ? $0 : nil }
        if let live = lastCodexLivePlanByID[account.id],
            newest.map({ live.observedAt > $0.observedAt }) ?? true
        {
            newest = live
        }
        guard let newest, let plan = newest.plan,
            let modified = codexLogOwners[account.id]?.modified, newest.observedAt > modified
        else { return nil }
        return plan.label
    }

    /// The Codex sign-in with the newest plan, for a ChatGPT sign-in only
    /// (status "ChatGPT", or a plan label set from an earlier report). Without
    /// a usable newest plan it reads "ChatGPT" again, as the status said.
    private func codexRelabeled(
        _ signIn: AccountSignInState, for account: Account, logs: CodexLogsOnce
    ) async -> AccountSignInState? {
        guard case .signedIn(let shown?) = signIn,
            shown == "ChatGPT" || CodexPlan.allCases.contains(where: { $0.label == shown })
        else { return nil }
        let report = await logs.report()
        return .signedIn(plan: codexPlanLabel(report, for: account) ?? "ChatGPT")
    }

    private func statusCommand(
        _ command: String,
        arguments: [String],
        for account: Account,
        parse: (Int32, String, String) -> AccountSignInState
    ) async -> AccountSignInState {
        guard let path = environment.executablePath(command) else { return .clientMissing }
        let overlay = rootEnvironmentOverlay(for: account)
        let result: (exitCode: Int32, stdout: String, stderr: String)?
        if !overlay.isEmpty, let runWithEnv = environment.runStatusWithEnvironment {
            result = await runWithEnv(path, arguments, overlay)
        } else {
            result = await environment.runStatus(path, arguments)
        }
        guard let result else { return .checkFailed }
        return parse(result.exitCode, result.stdout, result.stderr)
    }

    // MARK: Quota

    /// The balance request may carry the stored key only when the key
    /// capability is `verifiedBy` exactly this account's quota source.
    static func sendsKeyToQuotaSource(_ descriptor: UsageAccountDescriptor) -> Bool {
        guard case .verifiedBy(let source) = descriptor.keyCapability else { return false }
        return source == descriptor.quotaSource
    }

    /// Nil keeps the current quota state (a throttled balance fetch).
    private func readQuota(
        _ account: Account,
        cliSignIn: AccountSignInState,
        key: AccountKeyState,
        force: Bool,
        revision: Int,
        reads: SecretReads,
        logs: CodexLogsOnce? = nil
    ) async -> AccountQuotaState? {
        let id = account.id
        let descriptor = account.descriptor
        let signIn = Account.combined(cliSignIn: cliSignIn, key: key)
        let now = environment.now()
        if descriptor.quotaSource == .antigravityStatusLine {
            return await readAntigravityQuota(
                account, cliSignIn: cliSignIn, force: force, revision: revision, now: now)
        }
        // A check that gave no answer is no sign-out: the last value stays,
        // with its own time (owner decision 2026-11-25).
        if cliSignIn == .checkFailed, descriptor.signInCapability.check != nil,
            descriptor.quotaSource != .none, !Self.sendsKeyToQuotaSource(descriptor)
        {
            return nil
        }
        guard signIn.isConnected else {
            // Unchecked, or a key that cannot be read without asking: keep
            // the last value shown rather than claim there is none.
            // An unread key counts only where the key feeds the quota: it never
            // hides a sign-out the client stated.
            let keyMayFeedQuota = key == .readFailed && Self.sendsKeyToQuotaSource(descriptor)
            return signIn == .unknown || signIn == .keyInaccessible || keyMayFeedQuota
                ? nil : .notConnected
        }
        switch descriptor.quotaSource {
        case .none:
            return .notProvided
        // The client's own figures belong to its sign-in; a key that is
        // only stored next to a signed-out client reads nothing.
        case .claudeStatusLine:
            guard cliSignIn.isConnected else { return .notConnected }
            return await readClaudeQuota(account, force: force, revision: revision, now: now)
        case .codexRollout:
            guard cliSignIn.isConnected else { return .notConnected }
            if cliSignIn == .signedIn(plan: "API-Schlüssel") {
                return .notProvided
            }
            return await readCodexQuota(
                account, force: force, revision: revision, now: now,
                logs: logs ?? makeCodexLogsOnce(for: account))
        case .antigravityStatusLine:
            return .noRecentValue
        case .museUsage:
            guard cliSignIn.isConnected else { return .notConnected }
            return await readMuseQuota(account, force: force, revision: revision, now: now)
        case .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage:
            // A key leaves the Mac only for the source its capability names;
            // a `storedOnly` or handed-over key is never sent.
            guard Self.sendsKeyToQuotaSource(descriptor) else { return .notProvided }
            if !force, let last = lastBalanceFetch[id],
                now.timeIntervalSince(last) < Self.balanceRefreshInterval,
                self.account(id: id)?.quota != .loading
            {
                return nil
            }
            let key: String
            switch reads.read(Self.keyItem(descriptor, instance: account.instance)) {
            case .value(let value): key = value
            case .missing: return .notConnected
            case .inaccessible, .failed: return nil
            }
            guard isCurrent(id, revision) else { return nil }
            lastBalanceFetch[id] = now
            update(id) { $0.quota = .loading }
            let fetched = await environment.fetcher.fetch(descriptor.quotaSource, apiKey: key)
            guard isCurrent(id, revision) else { return nil }
            switch fetched {
            case .reading(let reading): return .current(reading, observedAt: environment.now())
            case .unauthorized: return .unauthorized
            case .forbidden: return .forbidden
            case .unavailable: return .unavailable
            case .failed:
                // A failure is not a fresh value: release the throttle so the
                // next open tries again, as the card note promises.
                lastBalanceFetch[id] = nil
                return .failed
            }
        }
    }

    /// Antigravity CLI's own `/usage` answer first; without one the newest
    /// status-line snapshot, never older than the value already shown. Signed
    /// out there is no value: the snapshot could be another account's.
    private func readAntigravityQuota(
        _ account: Account, cliSignIn: AccountSignInState, force: Bool, revision: Int, now: Date
    ) async -> AccountQuotaState? {
        let id = account.id
        guard account.instance.isFirst else { return .notConnected }
        switch cliSignIn {
        case .signedIn:
            if antigravitySignInSeenAtByID[id] == nil { antigravitySignInSeenAtByID[id] = now }
            let throttled =
                !force
                && lastAntigravityLiveAttemptByID[id].map {
                    now.timeIntervalSince($0) < Self.balanceRefreshInterval
                } ?? false
            if !throttled, let command = account.descriptor.signInCapability.command,
                let path = environment.executablePath(command)
            {
                lastAntigravityLiveAttemptByID[id] = now
                let live = await environment.antigravityLiveQuota(path)
                guard isCurrent(id, revision) else { return nil }
                if let live {
                    let answeredAt = environment.now()
                    let state = Self.windowState(live, observedAt: answeredAt, now: answeredAt)
                    if case .current = state { return state }
                }
            }
        case .checkFailed, .unknown:
            // An unchecked sign-in keeps what is shown and adds nothing.
            return nil
        default:
            lastAntigravityLiveAttemptByID[id] = nil
            antigravitySignInSeenAtByID[id] = nil
            return .notConnected
        }
        let snapshotLoader = environment.antigravitySnapshot
        let loaded = await Task.detached(priority: .utility) { snapshotLoader() }.value
        guard isCurrent(id, revision) else { return nil }
        // A snapshot from before the sign-in this run saw may be another
        // account's, as with Claude (plan F10).
        let signInSeenAt = antigravitySignInSeenAtByID[id] ?? now
        let snapshot = loaded.flatMap { $0.observedAt > signInSeenAt ? $0 : nil }
        let shown = self.account(id: id)?.quota
        if let snapshot {
            if case .current(_, let observedAt)? = shown, observedAt >= snapshot.observedAt { return nil }
            let state = Self.windowState(snapshot.windows, observedAt: snapshot.observedAt, now: now)
            if case .current = state { return state }
        }
        if case .current? = shown { return nil }
        return .noRecentValue
    }

    /// Meta Muse live quota through `muse usage --json` (local subprocess,
    /// throttled to 60 s unless forced).
    private func readMuseQuota(
        _ account: Account, force: Bool, revision: Int, now: Date
    ) async -> AccountQuotaState? {
        let id = account.id
        let shown = self.account(id: id)?.quota
        let throttled =
            !force
            && lastMuseLiveAttemptByID[id].map {
                now.timeIntervalSince($0) < Self.balanceRefreshInterval
            } ?? false
        if !throttled, let command = account.descriptor.signInCapability.command,
            let path = environment.executablePath(command)
        {
            lastMuseLiveAttemptByID[id] = now
            let live = await environment.museLiveQuota(path)
            guard isCurrent(id, revision) else { return nil }
            if let live {
                if !live.limitsProvided { return .notProvided }
                let answeredAt = environment.now()
                let state = Self.windowState(live.windows, observedAt: answeredAt, now: answeredAt)
                if case .current = state { return state }
            }
        }
        guard isCurrent(id, revision) else { return nil }
        if case .current? = shown { return nil }
        if case .notProvided? = shown { return nil }
        return .noRecentValue
    }

    /// Claude Code's own answer first: `get_usage` reports the current
    /// windows without a running session, from the VS Code extension's
    /// sessions too. Without an answer, the status-line snapshot, but never
    /// a value older than the one already shown.
    private func readClaudeQuota(
        _ account: Account, force: Bool, revision: Int, now: Date
    ) async -> AccountQuotaState? {
        let id = account.id
        let descriptor = account.descriptor
        let shown = self.account(id: id)?.quota
        let throttled =
            !force
            && lastClaudeLiveAttemptByID[id].map {
                now.timeIntervalSince($0) < Self.balanceRefreshInterval
            } ?? false
        if !throttled, case .backgroundCLI(let command, _, _) = descriptor.signInCapability,
            let path = environment.executablePath(command)
        {
            lastClaudeLiveAttemptByID[id] = now
            let overlay = rootEnvironmentOverlay(for: account)
            let live: ClaudeUsageQuota.Reading?
            if !overlay.isEmpty, let liveWithEnv = environment.claudeLiveQuotaWithEnvironment {
                live = await liveWithEnv(path, overlay)
            } else {
                live = await environment.claudeLiveQuota(path)
            }
            guard isCurrent(id, revision) else { return nil }
            if let live {
                let answeredAt = environment.now()
                // Claude Code's explicit "no subscription limit" for this
                // sign-in (plan F4): a statement, shown as not provided.
                if !live.limitsProvided {
                    claudeNoLimitAtByID[id] = answeredAt
                    return .notProvided
                }
                let state = Self.windowState(live.windows, observedAt: answeredAt, now: answeredAt)
                if case .current = state {
                    claudeNoLimitAtByID[id] = nil
                    return state
                }
            }
        }
        guard isCurrent(id, revision) else { return nil }
        // Plan F10: a snapshot written at or before the sign-in AISM saw
        // may be another sign-in's; only Claude Code's own answer counts.
        // The shared `claude-code.json` snapshot belongs to instance 1 only.
        let signedInAt = claudeSignInSeenAtByID[id]
        let fallback: AccountQuotaState
        if account.instance.isFirst {
            fallback =
                environment.claudeSnapshot()
                .flatMap { snapshot in
                    signedInAt.flatMap { snapshot.observedDate > $0 ? snapshot : nil }
                }
                .map {
                    Self.windowState(
                        ClaudeQuotaFile.usageWindows(from: $0),
                        observedAt: $0.observedDate, now: now)
                } ?? .noRecentValue
        } else {
            fallback = .noRecentValue
        }
        if let noLimitAt = claudeNoLimitAtByID[id] {
            // Only a snapshot written after Claude Code's statement can
            // contradict it.
            if case .current(_, let fallbackAt) = fallback, fallbackAt > noLimitAt {
                claudeNoLimitAtByID[id] = nil
                return fallback
            }
            return .notProvided
        }
        // A value shown from before the current sign-in is not kept either;
        // a live answer read in the same instant as the check came after it.
        if case .current(_, let shownAt)? = shown, let signedInAt, shownAt >= signedInAt {
            if case .current(_, let fallbackAt) = fallback, fallbackAt >= shownAt {
                return fallback
            }
            // Claude Code did not answer and the snapshot is older than (or
            // missing next to) what is shown: keep the newer reading.
            return nil
        }
        return fallback
    }

    /// Plan F10: moves the Claude sign-in time on the first signed-in check,
    /// a return from signed out and a changed plan or method. A failed or
    /// unchecked state proves nothing and leaves it. Claude Code's "no
    /// subscription limit" (plan F4) belongs to the sign-in it answered for
    /// and goes when the gate moves.
    private func noteClaudeSignIn(
        _ signIn: AccountSignInState, method: ClaudeAuthMethod, id: String
    ) {
        switch signIn {
        case .signedIn:
            guard claudeSignInSeenByID[id] != signIn || claudeSignInSeenMethodByID[id] != method else {
                return
            }
            claudeSignInSeenAtByID[id] = environment.now()
            claudeSignInSeenByID[id] = signIn
            claudeSignInSeenMethodByID[id] = method
            claudeNoLimitAtByID[id] = nil
        case .signedOut, .clientMissing:
            claudeSignInSeenAtByID[id] = nil
            claudeSignInSeenByID[id] = nil
            claudeSignInSeenMethodByID[id] = nil
        default:
            return
        }
    }

    /// Codex's own answer first: `codex app-server` reports the current
    /// windows without a running session, and it fully replaces older log
    /// windows (a log once carried a wrong weekly reset). Without an answer,
    /// the live rollout sample, then the session logs, but never a value
    /// older than the one already shown.
    private func readCodexQuota(
        _ account: Account, force: Bool, revision: Int, now: Date,
        logs: CodexLogsOnce
    ) async -> AccountQuotaState? {
        let id = account.id
        let descriptor = account.descriptor
        let shown = self.account(id: id)?.quota
        // Within a minute of the last attempt, answered or not, Codex is not
        // asked again unless forced; the local sources below still apply.
        let throttled =
            !force
            && lastCodexLiveAttemptByID[id].map {
                now.timeIntervalSince($0) < Self.balanceRefreshInterval
            } ?? false
        if !throttled, case .backgroundCLI(let command, _, _) = descriptor.signInCapability,
            let path = environment.executablePath(command)
        {
            lastCodexLiveAttemptByID[id] = now
            let live = await stableCodexLiveRead(path, account: account, revision: revision)
            guard isCurrent(id, revision) else { return nil }
            _ = codexLocalBoundary(account)
            if let live {
                let answeredAt = environment.now()
                let state = Self.windowState(live.windows, observedAt: answeredAt, now: answeredAt)
                if case .current = state {
                    lastCodexLivePlanByID[id] = (live.plan, answeredAt)
                    return state
                }
            }
        }
        guard isCurrent(id, revision) else { return nil }
        // A live session's sample is the newest local value (instance 1);
        // without one, the last limits Codex wrote to its own session logs.
        // Like the plan label, only a value written after the current sign-in
        // counts: an earlier one could belong to another account (plan F6).
        let signedInAt = codexLocalBoundary(account)
        func eligible(_ local: (windows: [UsageWindow], observedAt: Date)?) -> AccountQuotaState? {
            guard let local, let signedInAt, local.observedAt > signedInAt,
                case .current(let reading, let stamp) = Self.windowState(
                    local.windows, observedAt: local.observedAt, now: now)
            else { return nil }
            return .current(reading, observedAt: stamp)
        }

        // Check the account boundary before choosing a source. A previous
        // login's still-open rollout must not mask a newer log entry.
        let fallback: AccountQuotaState
        if account.instance.isFirst, let current = eligible(environment.codexWindows()) {
            fallback = current
        } else if signedInAt != nil {
            let logged = await logs.report().windows
            guard isCurrent(id, revision) else { return nil }
            let afterRead = codexLocalBoundary(account)
            guard afterRead == signedInAt, !logs.invalidated else {
                lastCodexLivePlanByID[id] = nil
                codexSignInModifiedAtByID[id] = afterRead
                return .noRecentValue
            }
            fallback = eligible(logged) ?? .noRecentValue
        } else {
            fallback = .noRecentValue
        }
        // A shown value from before a newer sign-in goes as well (plan F6).
        if case .current(_, let shownAt)? = shown, signedInAt.map({ shownAt > $0 }) ?? true {
            if case .current(_, let fallbackAt) = fallback, fallbackAt >= shownAt {
                return fallback
            }
            // Codex did not answer and the local value is older than (or
            // missing next to) what is shown: keep the newer reading.
            return nil
        }
        return fallback
    }

    /// One live read whose `~/.codex/auth.json` (or `$CODEX_HOME/auth.json`)
    /// stayed the same throughout. `codex login` to another account during the
    /// read could make the old account's answer look newer than the new sign-in,
    /// and Codex rewrites the file itself when it refreshes its token, typically
    /// on the first start after idle. So a read during which the file changed is
    /// retried once at once (part of the same attempt, not throttled); that retry
    /// counts only if the file stays unchanged across it. Nil otherwise.
    private func stableCodexLiveRead(
        _ path: String, account: Account, revision: Int
    ) async -> CodexAppServerQuota.Reading? {
        let id = account.id
        let overlay = rootEnvironmentOverlay(for: account)
        for _ in 0..<2 where isCurrent(id, revision) {
            let before = credentialFingerprint(relativePath: Self.codexCredentialPath, for: account)
            let live: CodexAppServerQuota.Reading?
            if !overlay.isEmpty, let liveWithEnv = environment.codexLiveQuotaWithEnvironment {
                live = await liveWithEnv(path, overlay)
            } else {
                live = await environment.codexLiveQuota(path)
            }
            if credentialFingerprint(relativePath: Self.codexCredentialPath, for: account) == before {
                return live
            }
        }
        return nil
    }

    /// The last value the provider reported, however old: a signed-in
    /// account always shows its limit (operator decision 2026-10-01). Not a
    /// live claim: `observedAt` travels with it, the overview prints the age
    /// and dims a value older than 15 minutes, and a window past its reset
    /// shows an empty dimmed bar with "Unbekannt", never an old percentage
    /// (owner decision 2026-10-06). Only a timestamp far in the future is
    /// refused.
    static func windowState(
        _ windows: [UsageWindow], observedAt: Date, now: Date
    ) -> AccountQuotaState {
        guard !windows.isEmpty, observedAt <= now.addingTimeInterval(QuotaClock.futureTolerance)
        else { return .noRecentValue }
        return .current(
            .windows(windows.sorted { $0.windowMinutes < $1.windowMinutes }),
            observedAt: observedAt)
    }

    /// Shows a quota state; a current balance also feeds the in-memory
    /// baseline of this run.
    private func apply(_ quota: AccountQuotaState, to id: String) {
        if case .current(.balance(let amounts), _) = quota {
            balanceBaselines.record(amounts, for: id)
        }
        update(id) { $0.quota = quota }
    }

    /// The balance difference since the first reading and, for accounts in
    /// `sessionModelPrefixes`, the tokens of live sessions on their models.
    private func updateConsumption(_ id: String) {
        let tokens = Self.sessionModelPrefixes[id].flatMap { environment.sessionModelTokens($0) }
        let consumption = BalanceConsumption(
            sessionTokens: tokens?.totals ?? UsageTokenTotals(),
            sessionTokensIncomplete: tokens?.incomplete ?? false,
            spentSinceAppStart: balanceBaselines.spent(for: id))
        update(id) { $0.consumption = consumption.hasContent ? consumption : nil }
    }

    private func update(_ id: String, _ change: (inout Account) -> Void) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let previous = accounts[index]
        var account = previous
        change(&account)
        if account != previous {
            accounts[index] = account
            if account.cliSignIn != previous.cliSignIn || account.quota != previous.quota {
                environment.onAccountsStateChanged()
            }
        }
    }
}
