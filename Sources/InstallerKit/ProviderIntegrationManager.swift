import Darwin
import Foundation

public enum ProviderConfigurationState: String, Codable, Equatable, Sendable {
    case configured
    case unchanged
    case missing
    case degraded
    case blocked
    case notDetected
}

public enum ProviderConfigurationReason: String, Codable, Equatable, Sendable {
    case none
    case configurationConflict
    case malformedConfiguration
    case managedPolicy
    case unreadableConfiguration
    case receiverUnavailable
    case unsafeReceiver
    /// Installed hook command matches, but the relay executable is missing or not runnable.
    case brokenRelayTarget
    /// `--socket` path exceeds the unix domain socket sun_path limit.
    case socketPathTooLong
    /// An unattended reconcile run was refused by the write brake. Not a
    /// configuration fault: the file was left exactly as it was.
    case automaticWriteBudgetExhausted
    /// A provider file AISM writes into (or its directory) is readable or
    /// writable by other users and AISM could not narrow it: a foreign owner,
    /// an unexpected file type or a refused chmod.
    case unsafePermissions
    /// A non-production build refused to write inside the user's real home
    /// directory without `--allow-real-providers`.
    case developmentIsolation
}

public enum ProviderIntegrationChannel: String, Codable, Equatable, Sendable, CaseIterable {
    case hooks
    case otel
    case controlledRuntime
    case localRecovery
    case processLiveness
}

public enum ProviderChannelState: String, Codable, Equatable, Sendable {
    case observed
    case configuredUnverified
    case missing
    case degraded
    case blocked
    case unavailable
}

public struct ProviderChannelHealth: Codable, Equatable, Sendable {
    public var channel: ProviderIntegrationChannel
    public var state: ProviderChannelState
    public var reason: ProviderConfigurationReason
    public var lastObservedAt: Date?
    public var evidenceCount: Int

    public init(
        channel: ProviderIntegrationChannel,
        state: ProviderChannelState,
        reason: ProviderConfigurationReason = .none,
        lastObservedAt: Date? = nil,
        evidenceCount: Int = 0
    ) {
        self.channel = channel
        self.state = state
        self.reason = reason
        self.lastObservedAt = lastObservedAt
        self.evidenceCount = evidenceCount
    }
}

public struct ProviderIntegrationResult: Codable, Equatable, Sendable {
    public var provider: String
    public var state: ProviderConfigurationState
    public var reason: ProviderConfigurationReason
    public var backupFileName: String?
    /// Where that backup actually is, for callers that report it to a human.
    /// Deliberately outside `CodingKeys`: the journal keeps storing the bare
    /// file name, so this carries no path into persisted state and a decoded
    /// record has no live location to offer.
    public var backupURL: URL?
    public var detectedVersion: String?
    public var capabilities: [String]
    public var lastSuccessfulObservation: Date?
    public var observedSensors: Int
    public var channels: [ProviderChannelHealth]
    /// True when the only change was narrowing a file or directory mode. Such
    /// a run is still `configured` for the audit history and the health
    /// refresh, but it spends no automatic write budget. Outside `CodingKeys`
    /// like `backupURL`, so the journal format is unchanged.
    public var modeRepairOnly = false

    public init(
        provider: String,
        state: ProviderConfigurationState,
        reason: ProviderConfigurationReason = .none,
        backupFileName: String? = nil,
        backupURL: URL? = nil,
        detectedVersion: String? = nil,
        capabilities: [String] = [],
        lastSuccessfulObservation: Date? = nil,
        observedSensors: Int = 0,
        channels: [ProviderChannelHealth] = []
    ) {
        self.provider = provider
        self.state = state
        self.reason = reason
        self.backupFileName = backupFileName
        self.backupURL = backupURL
        self.detectedVersion = detectedVersion
        self.capabilities = capabilities
        self.lastSuccessfulObservation = lastSuccessfulObservation
        self.observedSensors = observedSensors
        self.channels = channels
    }

    private enum CodingKeys: String, CodingKey {
        case provider, state, reason, backupFileName, detectedVersion
        case capabilities, lastSuccessfulObservation, observedSensors, channels
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        provider = try values.decode(String.self, forKey: .provider)
        state = try values.decode(ProviderConfigurationState.self, forKey: .state)
        reason =
            try values.decodeIfPresent(
                ProviderConfigurationReason.self, forKey: .reason) ?? .none
        backupFileName = try values.decodeIfPresent(
            String.self, forKey: .backupFileName)
        backupURL = nil
        detectedVersion = try values.decodeIfPresent(
            String.self, forKey: .detectedVersion)
        capabilities =
            try values.decodeIfPresent(
                [String].self, forKey: .capabilities) ?? []
        lastSuccessfulObservation = try values.decodeIfPresent(
            Date.self, forKey: .lastSuccessfulObservation)
        observedSensors =
            try values.decodeIfPresent(
                Int.self, forKey: .observedSensors) ?? 0
        channels =
            try values.decodeIfPresent(
                [ProviderChannelHealth].self, forKey: .channels) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(provider, forKey: .provider)
        try values.encode(state, forKey: .state)
        try values.encode(reason, forKey: .reason)
        try values.encodeIfPresent(backupFileName, forKey: .backupFileName)
        try values.encodeIfPresent(detectedVersion, forKey: .detectedVersion)
        try values.encode(capabilities, forKey: .capabilities)
        try values.encodeIfPresent(
            lastSuccessfulObservation, forKey: .lastSuccessfulObservation)
        try values.encode(observedSensors, forKey: .observedSensors)
        try values.encode(channels, forKey: .channels)
    }
}

public struct ProviderConfigurationPaths: Equatable, Sendable {
    public var claude: URL
    /// Codex OTel configuration (`~/.codex/config.toml`).
    public var codex: URL
    /// Codex native hook configuration (`~/.codex/hooks.json`).
    public var codexHooks: URL
    public var gemini: URL
    public var kimi: URL
    /// Managed Grok hooks file (`~/.grok/hooks/aism-session-monitor.json`).
    public var grok: URL
    /// Qwen Code settings (`~/.qwen/settings.json`).
    public var qwen: URL
    /// Managed OpenCode plugin bridge
    /// (`~/.config/opencode/plugins/aism-session-monitor.js`).
    public var opencode: URL
    /// Managed MiMo Code plugin bridge
    /// (`~/.config/mimocode/plugins/aism-session-monitor.js`).
    public var mimoCode: URL
    /// Muse Code settings (`~/.config/muse/settings.json`).
    public var museCode: URL
    /// Cursor user hooks (`~/.cursor/hooks.json`). Project hooks are never written.
    public var cursorHooks: URL
    /// Antigravity hooks (`~/.gemini/config/hooks.json`). Its group lives beside
    /// the Gemini CLI settings file, which this installer never touches.
    public var antigravityHooks: URL
    /// Antigravity CLI status-line settings (`~/.gemini/antigravity-cli/settings.json`).
    public var antigravityStatusLine: URL
    /// Cline CLI hooks directory (`~/.cline/hooks`).
    public var clineHooksDirectory: URL
    /// Factory Droid settings (`~/.factory/settings.json`).
    public var droid: URL
    /// Mistral Vibe configuration (`~/.vibe/config.toml`).
    public var mistralVibe: URL

    /// The home the Antigravity directories are looked up in. Derived from
    /// `antigravityHooks`, so a redirected root stays consistent.
    public var antigravityHome: URL {
        antigravityHooks
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    public init(root: URL, claude: URL? = nil) {
        self.claude = claude ?? root.appendingPathComponent(".claude/settings.json")
        self.codex = root.appendingPathComponent(".codex/config.toml")
        self.codexHooks = root.appendingPathComponent(".codex/hooks.json")
        self.gemini = root.appendingPathComponent(".gemini/settings.json")
        self.kimi = root.appendingPathComponent(".kimi-code/config.toml")
        self.grok =
            root
            .appendingPathComponent(".grok/hooks")
            .appendingPathComponent("aism-session-monitor.json")
        self.qwen = root.appendingPathComponent(".qwen/settings.json")
        self.opencode = OpenCodePluginInstaller.pluginURL(root: root)
        self.mimoCode = OpenCodePluginInstaller.pluginURL(
            root: root, client: OpenCodePluginInstaller.mimoCode)
        self.museCode = root.appendingPathComponent(".config/muse/settings.json")
        self.cursorHooks = root.appendingPathComponent(".cursor/hooks.json")
        self.antigravityHooks = root.appendingPathComponent(".gemini/config/hooks.json")
        self.antigravityStatusLine = AntigravityStatusLineInstaller.settingsURL(home: root)
        self.clineHooksDirectory = ClineHookInstaller.hooksDirectory(home: root)
        self.droid = DroidHookInstaller.settingsURL(home: root)
        self.mistralVibe = MistralVibeHookInstaller.configURL(home: root)
    }

    /// Grok home directory (`~/.grok`), parent of the hooks directory.
    public var grokHome: URL {
        grok.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// OpenCode home directory (`~/.config/opencode`), parent of the plugins
    /// directory. Four components up from the managed file (file → plugins →
    /// opencode → .config → home), then the canonical home-relative path.
    public var opencodeHome: URL {
        Self.clientHome(ofPlugin: opencode)
    }

    /// MiMo Code home directory (`~/.config/mimocode`).
    public var mimoCodeHome: URL {
        Self.clientHome(ofPlugin: mimoCode)
    }

    /// Two components up from the managed file (file → plugins → client home).
    private static func clientHome(ofPlugin plugin: URL) -> URL {
        plugin.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Directory scanned by Grok for hook JSON (`~/.grok/hooks`).
    public var grokHooksDirectory: URL {
        grok.deletingLastPathComponent()
    }
}

public struct OTLPInstallConfiguration: Equatable, Sendable {
    public var endpoint: URL
    public var bearerToken: String

    public init(endpoint: URL, bearerToken: String) {
        self.endpoint = endpoint
        self.bearerToken = bearerToken
    }

    public var isSafeLoopback: Bool {
        endpoint.scheme == "http"
            && endpoint.host == "127.0.0.1"
            && endpoint.path == "/v1/logs"
            && !bearerToken.isEmpty
    }
}

/// Safe, idempotent configuration of provider-owned lifecycle channels.
/// Only entries carrying AISM's fixed marker, or an AISM managed TOML block,
/// are ever replaced. Unknown structures are reported and preserved.
public enum ProviderIntegrationManager {
    public static let supportedProviders = [
        "claude-code", "codex", "gemini-cli", "grok", "kimi-code", "qwen-code",
        "opencode", "mimo-code", "muse-code", "cursor", "antigravity",
        "cline", "droid", "mistral-vibe",
    ]

    private static let marker = "aism-session-monitor"
    private static let blockStart = "# >>> AISM session monitoring"
    private static let blockEnd = "# <<< AISM session monitoring"
    private static let geminiEvents = [
        "SessionStart", "BeforeAgent", "Notification", "AfterAgent", "SessionEnd",
    ]
    private static let grokEvents = [
        "SessionStart", "UserPromptSubmit", "Stop", "StopFailure",
        "Notification", "SessionEnd",
    ]
    private static let kimiEvents = [
        "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
        "PermissionResult", "Stop", "StopFailure", "Interrupt", "SessionEnd",
    ]
    private static let qwenEvents = [
        "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
        "PostToolUse", "Stop", "StopFailure", "SessionEnd",
    ]
    /// Muse lifecycle hooks. `PostToolUse` clears a pending permission because
    /// Muse has no "permission answered" event. LLM, compact, and subagent
    /// events are never installed: the mapper rejects them, and the LLM events
    /// carry request bodies.
    static let museEvents = [
        "SessionStart", "UserPromptSubmit", "PermissionRequest", "Notification",
        "PostToolUse", "PostToolUseFailure", "Stop", "StopFailure", "SessionEnd",
    ]

    /// Reconciles every provider's managed entries.
    ///
    /// - Parameter writeGuard: the brake for *unattended* runs. The app's
    ///   60-second tick passes `AutomaticWriteGuard.shared`; explicit user
    ///   actions and the CLI pass `nil`, because a person asking for a repair is
    ///   not a loop that needs rationing. When the guard refuses, no provider is
    ///   touched at all and every entry reports
    ///   `.automaticWriteBudgetExhausted`, so the refusal is visible instead of
    ///   looking like a healthy quiet tick.
    public static func reconcile(
        paths: ProviderConfigurationPaths,
        relayInvocation: RelayInvocation,
        otlp: OTLPInstallConfiguration? = nil,
        onlyDetected: Bool = false,
        now: Date = Date(),
        writeGuard: AutomaticWriteGuard? = nil,
        executableLookup: (String) -> String? = { ProviderVersionDetector.executablePath(named: $0) },
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> [ProviderIntegrationResult] {
        if let writeGuard, let refusal = writeGuard.permitWrites(now: now) {
            return refusedResults(refusal)
        }
        func guardTarget(
            _ provider: String,
            targets: [URL],
            detected: Bool = true,
            work: () -> ProviderIntegrationResult
        ) -> ProviderIntegrationResult {
            let isolated = targets.allSatisfy {
                DevelopmentIsolationGuard.allowsWrite(
                    to: $0,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            }
            if !isolated {
                if onlyDetected && !detected {
                    return result(provider, .notDetected)
                }
                return result(provider, .blocked, .developmentIsolation)
            }
            return work()
        }
        let results = [
            guardTarget(
                "claude-code", targets: [paths.claude],
                detected: isDetected(paths.claude)
            ) {
                reconcileClaude(
                    at: paths.claude, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardTarget(
                "codex", targets: [paths.codex, paths.codexHooks],
                detected: isCodexDetected(configURL: paths.codex)
                    || isDetected(paths.codexHooks)
            ) {
                reconcileCodex(
                    configURL: paths.codex, hooksURL: paths.codexHooks,
                    relayInvocation: relayInvocation, otlp: otlp,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "gemini-cli", targets: [paths.gemini],
                detected: isDetected(paths.gemini)
            ) {
                reconcileGemini(
                    at: paths.gemini, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "grok", targets: [paths.grok],
                detected: isDetectedGrok(managedFile: paths.grok)
            ) {
                reconcileGrok(
                    at: paths.grok, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "kimi-code", targets: [paths.kimi],
                detected: isDetected(paths.kimi)
            ) {
                reconcileKimi(
                    at: paths.kimi, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "qwen-code", targets: [paths.qwen],
                detected: isDetected(paths.qwen)
            ) {
                reconcileQwen(
                    at: paths.qwen, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "opencode", targets: [paths.opencode],
                detected: isDetectedOpenCode(managedFile: paths.opencode, home: paths.opencodeHome)
            ) {
                reconcileOpenCode(
                    at: paths.opencode, home: paths.opencodeHome,
                    relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            // MiMo Code is written only where its home already exists, even on
            // an explicit run: no MiMo directory for users without MiMo.
            guardTarget(
                "mimo-code", targets: [paths.mimoCode],
                detected: isDetectedOpenCode(managedFile: paths.mimoCode, home: paths.mimoCodeHome)
            ) {
                reconcileOpenCode(
                    at: paths.mimoCode, home: paths.mimoCodeHome,
                    relayInvocation: relayInvocation,
                    onlyDetected: true, now: now,
                    client: OpenCodePluginInstaller.mimoCode,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardTarget(
                "muse-code", targets: [paths.museCode],
                detected: isDetected(paths.museCode)
                    || executableLookup("muse") != nil
            ) {
                reconcileMuse(
                    at: paths.museCode, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now,
                    executableLookup: executableLookup)
            },
            guardTarget(
                "cursor", targets: [paths.cursorHooks],
                detected: isDetected(paths.cursorHooks)
            ) {
                reconcileCursor(
                    at: paths.cursorHooks, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "antigravity",
                targets: [paths.antigravityHooks, paths.antigravityStatusLine],
                detected: isDetectedAntigravity(home: paths.antigravityHome)
            ) {
                reconcileAntigravity(
                    at: paths.antigravityHooks,
                    statusLineURL: paths.antigravityStatusLine,
                    home: paths.antigravityHome,
                    relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardTarget(
                "cline",
                targets: [paths.clineHooksDirectory],
                detected: ClineHookInstaller.isDetected(hooksDirectory: paths.clineHooksDirectory)
            ) {
                reconcileCline(
                    hooksDirectory: paths.clineHooksDirectory,
                    relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardTarget(
                "droid",
                targets: [paths.droid],
                detected: DroidHookInstaller.isDetected(settingsURL: paths.droid)
            ) {
                reconcileDroid(
                    at: paths.droid, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
            guardTarget(
                "mistral-vibe",
                targets: [paths.mistralVibe],
                detected: MistralVibeHookInstaller.isDetected(configURL: paths.mistralVibe)
            ) {
                reconcileMistralVibe(
                    at: paths.mistralVibe, relayInvocation: relayInvocation,
                    onlyDetected: onlyDetected, now: now)
            },
        ]
        // Only a run that actually changed something spends budget. A quiet
        // tick on a healthy installation must stay free, or the brake would
        // ration exactly the case it has no reason to bound.
        if let writeGuard,
            results.contains(where: { $0.state == .configured && !$0.modeRepairOnly })
        {
            writeGuard.recordWrite(now: now)
        }
        return results
    }

    /// Exactly the identifiers the rest of the product uses. They were
    /// "kimi"/"qwen" here and "kimi-code"/"qwen-code" everywhere else, so a
    /// refused run named two providers under identifiers that appear nowhere
    /// in status or audit output.
    private static let reconciledProviders = [
        "claude-code", "codex", "gemini-cli", "grok", "kimi-code", "qwen-code",
        "opencode", "mimo-code", "muse-code", "cursor", "antigravity",
        "cline", "droid", "mistral-vibe",
    ]

    /// Removes AISM's managed entries from every provider, not just Claude.
    ///
    /// Until 2026-08-18 only `HookInstaller.uninstall` had a caller, so an
    /// uninstall left entries behind in five other configurations, all pointing
    /// at a relay that was about to disappear. `CodexHookInstaller.uninstall`
    /// existed with no caller at all; Gemini, Kimi, Qwen and Grok had no removal
    /// path in the first place.
    ///
    /// Every branch removes only what carries AISM's own marker, and a provider
    /// that is not installed is reported as `.notDetected` rather than treated
    /// as an error. Grok is the one case where removal means deleting a file:
    /// its hook document belongs to AISM alone.
    @discardableResult
    public static func uninstallAll(
        paths: ProviderConfigurationPaths,
        relayInvocation: RelayInvocation,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> [ProviderIntegrationResult] {
        func guardUninstall(
            _ provider: String,
            targets: [URL],
            detected: Bool,
            work: () -> ProviderIntegrationResult
        ) -> ProviderIntegrationResult {
            let isolated = targets.allSatisfy {
                DevelopmentIsolationGuard.allowsWrite(
                    to: $0,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            }
            if !isolated {
                return detected
                    ? result(provider, .blocked, .developmentIsolation)
                    : result(provider, .notDetected)
            }
            return work()
        }
        return [
            guardUninstall("claude-code", targets: [paths.claude], detected: isDetected(paths.claude)) {
                uninstallClaude(
                    at: paths.claude, relayInvocation: relayInvocation, now: now,
                    isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            },
            guardUninstall(
                "codex", targets: [paths.codex, paths.codexHooks],
                detected: isDetected(paths.codex) || isDetected(paths.codexHooks)
            ) {
                uninstallCodex(configURL: paths.codex, hooksURL: paths.codexHooks, now: now)
            },
            guardUninstall("gemini-cli", targets: [paths.gemini], detected: isDetected(paths.gemini)) {
                uninstallMarkedJSONHooks(
                    at: paths.gemini, provider: "gemini-cli",
                    events: geminiEvents, now: now)
            },
            guardUninstall("grok", targets: [paths.grok], detected: isDetectedGrok(managedFile: paths.grok)) {
                uninstallGrok(at: paths.grok)
            },
            guardUninstall("kimi-code", targets: [paths.kimi], detected: isDetected(paths.kimi)) {
                uninstallKimi(at: paths.kimi, now: now)
            },
            guardUninstall("qwen-code", targets: [paths.qwen], detected: isDetected(paths.qwen)) {
                uninstallMarkedJSONHooks(
                    at: paths.qwen, provider: "qwen-code",
                    events: qwenEvents, now: now)
            },
            guardUninstall(
                "opencode", targets: [paths.opencode],
                detected: isDetectedOpenCode(managedFile: paths.opencode, home: paths.opencodeHome)
            ) {
                uninstallOpenCode(
                    at: paths.opencode, home: paths.opencodeHome,
                    isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            },
            guardUninstall(
                "mimo-code", targets: [paths.mimoCode],
                detected: isDetectedOpenCode(managedFile: paths.mimoCode, home: paths.mimoCodeHome)
            ) {
                uninstallOpenCode(
                    at: paths.mimoCode, home: paths.mimoCodeHome,
                    client: OpenCodePluginInstaller.mimoCode,
                    isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            },
            guardUninstall("muse-code", targets: [paths.museCode], detected: isDetected(paths.museCode)) {
                uninstallMuse(at: paths.museCode, now: now)
            },
            guardUninstall("cursor", targets: [paths.cursorHooks], detected: isDetected(paths.cursorHooks)) {
                uninstallCursor(at: paths.cursorHooks, now: now)
            },
            guardUninstall(
                "antigravity",
                targets: [paths.antigravityHooks, paths.antigravityStatusLine],
                detected: FileManager.default.fileExists(atPath: paths.antigravityHooks.path)
                    || FileManager.default.fileExists(atPath: paths.antigravityStatusLine.path)
            ) {
                uninstallAntigravity(
                    at: paths.antigravityHooks,
                    statusLineURL: paths.antigravityStatusLine,
                    relayInvocation: relayInvocation,
                    now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardUninstall(
                "cline", targets: [paths.clineHooksDirectory],
                detected: ClineHookInstaller.isDetected(hooksDirectory: paths.clineHooksDirectory)
            ) {
                uninstallCline(
                    hooksDirectory: paths.clineHooksDirectory,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
            },
            guardUninstall(
                "droid", targets: [paths.droid],
                detected: isDetected(paths.droid)
            ) {
                uninstallMarkedJSONHooks(
                    at: paths.droid, provider: "droid",
                    events: HookInstaller.managedHookEvents, now: now)
            },
            guardUninstall(
                "mistral-vibe", targets: [paths.mistralVibe],
                detected: isDetected(paths.mistralVibe)
            ) {
                uninstallMistralVibe(at: paths.mistralVibe, now: now)
            },
        ]
    }

    private static func uninstallClaude(
        at url: URL,
        relayInvocation: RelayInvocation,
        now: Date,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("claude-code", .notDetected) }
        do {
            try HookInstaller.validate(settingsURL: url, permittingDisabled: true)
            try StatusLineInstaller.validate(settingsURL: url, executable: StatusLineInstaller.bridgeExecutable(for: relayInvocation))
            let statusLine = try StatusLineInstaller.uninstall(
                settingsURL: url, executable: StatusLineInstaller.bridgeExecutable(for: relayInvocation), now: now,
                isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            let outcome = try HookInstaller.uninstall(
                settingsURL: url, relayInvocation: relayInvocation, now: now,
                isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            let changed = outcome.changed || statusLine.changed
            return result(
                "claude-code", changed ? .configured : .unchanged,
                backup: outcome.backupURL ?? statusLine.backupURL)
        } catch HookInstaller.InstallerError.malformedHooks,
            HookInstaller.InstallerError.settingsNotAnObject,
            StatusLineInstaller.InstallerError.malformedStatusLine
        {
            return result("claude-code", .blocked, .malformedConfiguration)
        } catch {
            return result("claude-code", .blocked, blockedReason(error))
        }
    }

    /// Codex is configured through two independent files, so removal has to
    /// touch both: the native hooks in `hooks.json` and the OTel block in
    /// `config.toml`. Leaving the OTel block behind would keep pointing Codex at
    /// a receiver that no longer exists.
    private static func uninstallCodex(
        configURL: URL,
        hooksURL: URL,
        now: Date
    ) -> ProviderIntegrationResult {
        guard isDetected(configURL) || isDetected(hooksURL) else {
            return result("codex", .notDetected)
        }
        var changed = false
        var backup: URL?
        do {
            let outcome = try CodexHookInstaller.uninstall(hooksURL: hooksURL, now: now)
            changed = outcome.changed
            backup = outcome.backupURL
        } catch CodexHookInstaller.InstallerError.rootNotAnObject,
            CodexHookInstaller.InstallerError.malformedHooks,
            CodexHookInstaller.InstallerError.malformedFeaturesSetting
        {
            return result("codex", .blocked, .malformedConfiguration)
        } catch {
            return result("codex", .blocked, blockedReason(error))
        }

        let otel = removeManagedCodexBlock(at: configURL, now: now)
        guard otel.state != .blocked else { return otel }
        changed = changed || otel.state == .configured
        backup = backup ?? otel.backupURL
        return result("codex", changed ? .configured : .unchanged, backup: backup)
    }

    /// Takes AISM's managed `[otel]` block, and with it the receiver's bearer
    /// token, out of Codex's `config.toml`. It runs when the receiver stops or
    /// is lost, so it touches nothing else: no hooks, no write brake (it only
    /// removes what AISM wrote), and a foreign `[otel]` table stays.
    @discardableResult
    public static func removeCodexOTelBlock(
        paths: ProviderConfigurationPaths,
        now: Date = Date()
    ) -> ProviderIntegrationResult {
        removeManagedCodexBlock(at: paths.codex, now: now)
    }

    /// Withdraws an orphaned AISM-owned `[otel]` block from `config.toml`
    /// unconditionally at startup when no OTLP receiver is running (even under
    /// setup opt-out, pending consent, or write-budget exhaustion).
    @discardableResult
    public static func withdrawCrashLeftCodexOTel(
        paths: ProviderConfigurationPaths,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        guard
            DevelopmentIsolationGuard.allowsWrite(
                to: paths.codex,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
        else {
            return result("codex", .blocked, .developmentIsolation)
        }
        return removeManagedCodexBlock(at: paths.codex, now: now)
    }

    private static func removeManagedCodexBlock(
        at configURL: URL,
        now: Date
    ) -> ProviderIntegrationResult {
        do {
            let existing = try readText(configURL)
            guard !managedRange(in: existing).isMalformed else {
                return result("codex", .blocked, .malformedConfiguration)
            }
            let withoutManaged = removingManagedBlock(from: existing)
            guard withoutManaged != existing else { return result("codex", .unchanged) }
            // The managed block carries the local receiver's bearer token,
            // so the backup gets the cleaned text, never the block itself.
            let backup = try backUpIfPresent(
                configURL, now: now, replacementData: Data(withoutManaged.utf8))
            try writeText(withoutManaged, to: configURL)
            return result("codex", .configured, backup: backup)
        } catch {
            return result("codex", .blocked, blockedReason(error))
        }
    }

    /// Grok's hook document is written and owned by AISM, so removal is the
    /// deletion of that one file. Nothing else under `~/.grok` is touched.
    private static func uninstallGrok(at url: URL) -> ProviderIntegrationResult {
        guard isDetectedGrok(managedFile: url) else {
            return result("grok", .notDetected)
        }
        guard isSafeGrokManagedPath(url) else {
            return result("grok", .blocked, .unreadableConfiguration)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return result("grok", .unchanged)
        }
        do {
            let root = try readJSONObject(url)
            do {
                _ = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("grok", .blocked, .malformedConfiguration)
            }
            try FileManager.default.removeItem(at: url)
            return result("grok", .configured)
        } catch JSONConfigurationError.rootNotObject {
            return result("grok", .blocked, .malformedConfiguration)
        } catch {
            return result("grok", .blocked, blockedReason(error))
        }
    }

    private static func uninstallKimi(at url: URL, now: Date) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("kimi-code", .notDetected) }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("kimi-code", .blocked, .malformedConfiguration)
            }
            let updated = removingManagedBlock(from: existing)
            guard updated != existing else { return result("kimi-code", .unchanged) }
            let backup = try backUpIfPresent(url, now: now)
            try writeText(updated, to: url)
            return result("kimi-code", .configured, backup: backup)
        } catch {
            return result("kimi-code", .blocked, blockedReason(error))
        }
    }

    /// Gemini and Qwen share one settings shape: a `hooks` object whose event
    /// arrays hold entries whose inner hooks carry `name`. Only inner hooks with
    /// AISM's marker are dropped; an entry that held nothing else disappears
    /// with them, and an event left with no entries is removed rather than left
    /// as an empty array we never created.
    private static func uninstallMarkedJSONHooks(
        at url: URL,
        provider: String,
        events: [String],
        now: Date
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result(provider, .notDetected) }
        do {
            var root = try readJSONObject(url)
            guard root["hooks"] != nil else { return result(provider, .unchanged) }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result(provider, .blocked, .malformedConfiguration)
            }
            guard var hooks = root["hooks"] as? [String: Any] else {
                return result(provider, .blocked, .malformedConfiguration)
            }

            var changed = false
            for event in events {
                let entries = document.entries(for: event)
                guard !entries.isEmpty || hooks[event] != nil else { continue }
                var cleanedEntries: [[String: Any]] = []
                var removedOurHookHere = false
                for var entry in entries {
                    let inner = entry["hooks"] as? [[String: Any]] ?? []
                    let kept = inner.filter { hook in
                        hook["name"] as? String != marker
                    }
                    guard kept.count != inner.count else {
                        // Nothing of ours in here; leave it exactly as found.
                        cleanedEntries.append(entry)
                        continue
                    }
                    changed = true
                    removedOurHookHere = true
                    // Drop the entry only when it held our hook and nothing
                    // else at all. An entry that also carries siblings such as
                    // `matcher` keeps them, with an empty hook list.
                    if kept.isEmpty, entry.count == 1 {
                        continue
                    }
                    entry["hooks"] = kept
                    cleanedEntries.append(entry)
                }
                // Only remove the event when we emptied it. An array that was
                // already empty, or held only foreign entries, is not ours to
                // rewrite: doing so reported `.configured` for a file we never
                // touched.
                if cleanedEntries.isEmpty, removedOurHookHere {
                    hooks[event] = nil
                } else if !cleanedEntries.isEmpty {
                    hooks[event] = cleanedEntries
                }
            }

            guard changed else { return result(provider, .unchanged) }
            if hooks.isEmpty {
                root["hooks"] = [String: Any]()
            } else {
                root["hooks"] = hooks
            }
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result(provider, .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result(provider, .blocked, .malformedConfiguration)
        } catch {
            return result(provider, .blocked, blockedReason(error))
        }
    }

    private static func refusedResults(
        _ refusal: AutomaticWriteGuard.Refusal
    ) -> [ProviderIntegrationResult] {
        reconciledProviders.map {
            ProviderIntegrationResult(
                provider: $0,
                state: .blocked,
                reason: .automaticWriteBudgetExhausted)
        }
    }

    public static func status(
        paths: ProviderConfigurationPaths,
        relayInvocation: RelayInvocation,
        otlp: OTLPInstallConfiguration? = nil,
        probe: (String) -> ExecutableProbe = RelayPathCheck.probeExecutable(at:),
        executableLookup: (String) -> String? = { ProviderVersionDetector.executablePath(named: $0) }
    ) -> [ProviderIntegrationResult] {
        [
            statusClaude(at: paths.claude, relayInvocation: relayInvocation, probe: probe),
            statusCodex(
                configURL: paths.codex, hooksURL: paths.codexHooks,
                relayInvocation: relayInvocation, otlp: otlp, probe: probe),
            statusGemini(at: paths.gemini, relayInvocation: relayInvocation, probe: probe),
            statusGrok(at: paths.grok, relayInvocation: relayInvocation, probe: probe),
            statusKimi(at: paths.kimi, relayInvocation: relayInvocation, probe: probe),
            statusQwen(at: paths.qwen, relayInvocation: relayInvocation, probe: probe),
            statusOpenCode(
                at: paths.opencode, home: paths.opencodeHome,
                relayInvocation: relayInvocation, probe: probe),
            statusOpenCode(
                at: paths.mimoCode, home: paths.mimoCodeHome,
                relayInvocation: relayInvocation, probe: probe,
                client: OpenCodePluginInstaller.mimoCode),
            statusMuse(
                at: paths.museCode, relayInvocation: relayInvocation,
                probe: probe, executableLookup: executableLookup),
            statusCursor(at: paths.cursorHooks, relayInvocation: relayInvocation, probe: probe),
            statusAntigravity(
                at: paths.antigravityHooks,
                statusLineURL: paths.antigravityStatusLine,
                home: paths.antigravityHome,
                relayInvocation: relayInvocation, probe: probe),
            statusCline(
                hooksDirectory: paths.clineHooksDirectory,
                relayInvocation: relayInvocation, probe: probe),
            statusDroid(at: paths.droid, relayInvocation: relayInvocation, probe: probe),
            statusMistralVibe(
                at: paths.mistralVibe, relayInvocation: relayInvocation, probe: probe),
        ]
    }

    /// True when the invocation carries a `--socket` value that cannot fit in
    /// `sockaddr_un.sun_path`. Missing socket arguments are allowed (legacy).
    private static func socketPathTooLong(in invocation: RelayInvocation) -> Bool {
        guard let path = invocation.socketPathArgument else { return false }
        return !UnixSocketPath.fits(path)
    }

    /// Builds the provider-flagged command, preserving base args (including
    /// `--socket`) from the shared invocation.
    private static func providerFlaggedInvocation(
        _ relayInvocation: RelayInvocation,
        provider: String
    ) -> RelayInvocation {
        RelayInvocation(
            executable: relayInvocation.executable,
            arguments: relayInvocation.arguments + ["--provider", provider])
    }

    private static func configuredOrBrokenTarget(
        provider: String,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        if probe(relayInvocation.executable) != .ok {
            return result(provider, .degraded, .brokenRelayTarget)
        }
        return result(provider, .configured)
    }

    // MARK: Claude

    private static func reconcileClaude(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || isDetected(url) else {
            return result("claude-code", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("claude-code", .blocked, .socketPathTooLong)
        }
        do {
            try HookInstaller.validate(settingsURL: url)
            try StatusLineInstaller.validate(settingsURL: url, executable: StatusLineInstaller.bridgeExecutable(for: relayInvocation))
            let outcome = try HookInstaller.repair(
                settingsURL: url, relayInvocation: relayInvocation, now: now,
                isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            // Refuse ambiguous status-line ownership before changing hooks.
            let statusLine = try StatusLineInstaller.install(
                settingsURL: url, executable: StatusLineInstaller.bridgeExecutable(for: relayInvocation), now: now,
                isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            let changed = outcome.changed || statusLine.changed
            return result(
                "claude-code", changed ? .configured : .unchanged,
                backup: outcome.backupURL ?? statusLine.backupURL)
        } catch HookInstaller.InstallerError.hooksDisabled {
            // The file is perfectly readable; its owner switched hooks off.
            // Reporting that as unreadable sent the user looking for a broken
            // file. `statusClaude` has always called this `.managedPolicy`.
            return result("claude-code", .blocked, .managedPolicy)
        } catch HookInstaller.InstallerError.malformedHooks,
            HookInstaller.InstallerError.settingsNotAnObject,
            StatusLineInstaller.InstallerError.malformedStatusLine
        {
            return result("claude-code", .blocked, .malformedConfiguration)
        } catch {
            return result("claude-code", .blocked, blockedReason(error))
        }
    }

    private static func statusClaude(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("claude-code", .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result("claude-code", .blocked, .socketPathTooLong)
        }
        switch StatusLineInstaller.status(settingsURL: url, executable: StatusLineInstaller.bridgeExecutable(for: relayInvocation)) {
        case .malformed:
            return result("claude-code", .blocked, .malformedConfiguration)
        case .unreadable:
            return result("claude-code", .blocked, .unreadableConfiguration)
        case .installed, .missing, .foreign:
            break
        }
        switch HookInstaller.status(settingsURL: url, relayInvocation: relayInvocation) {
        case .complete:
            return configuredOrBrokenTarget(
                provider: "claude-code", relayInvocation: relayInvocation, probe: probe)
        case .missing, .partial:
            return result("claude-code", .missing)
        case .disabledGlobally:
            return result("claude-code", .blocked, .managedPolicy)
        case .malformed:
            return result("claude-code", .blocked, .malformedConfiguration)
        case .unreadable:
            return result("claude-code", .blocked, .unreadableConfiguration)
        }
    }

    // MARK: Gemini

    private static func reconcileGemini(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || isDetected(url) else {
            return result("gemini-cli", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("gemini-cli", .blocked, .socketPathTooLong)
        }
        do {
            var root = try readJSONObject(url)
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("gemini-cli", .blocked, .malformedConfiguration)
            }
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            let invocation = providerFlaggedInvocation(relayInvocation, provider: "gemini-cli")
            let managedHook: [String: Any] = [
                "name": marker,
                "type": "command",
                "command": invocation.displayCommand,
            ]
            var changed = false
            for event in geminiEvents {
                let entries = document.entries(for: event)
                var cleaned: [[String: Any]] = []
                var foundCurrent = false
                for var entry in entries {
                    let inner = entry["hooks"] as? [[String: Any]] ?? []
                    let kept = inner.filter {
                        guard $0["name"] as? String == marker else { return true }
                        if !foundCurrent && jsonObjectsEqual($0, managedHook) {
                            foundCurrent = true
                            return true
                        }
                        changed = true
                        return false
                    }
                    if !kept.isEmpty {
                        entry["hooks"] = kept
                        cleaned.append(entry)
                    } else if inner.isEmpty {
                        cleaned.append(entry)
                    } else {
                        changed = true
                    }
                }
                if !foundCurrent {
                    cleaned.append(["matcher": "*", "hooks": [managedHook]])
                    changed = true
                }
                if !jsonArraysEqual(entries, cleaned) {
                    hooks[event] = cleaned
                    changed = true
                }
            }
            guard changed else { return result("gemini-cli", .unchanged) }
            root["hooks"] = hooks
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result("gemini-cli", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("gemini-cli", .blocked, .malformedConfiguration)
        } catch {
            return result("gemini-cli", .blocked, blockedReason(error))
        }
    }

    private static func statusGemini(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("gemini-cli", .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result("gemini-cli", .blocked, .socketPathTooLong)
        }
        do {
            let root = try readJSONObject(url)
            guard root["hooks"] != nil else {
                return result("gemini-cli", .missing)
            }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("gemini-cli", .blocked, .malformedConfiguration)
            }
            let expected = providerFlaggedInvocation(relayInvocation, provider: "gemini-cli")
                .displayCommand
            let complete = geminiEvents.allSatisfy { event in
                document.entries(for: event).contains { entry in
                    guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
                    return inner.contains {
                        $0["name"] as? String == marker && $0["command"] as? String == expected
                    }
                }
            }
            guard complete else { return result("gemini-cli", .missing) }
            return configuredOrBrokenTarget(
                provider: "gemini-cli", relayInvocation: relayInvocation, probe: probe)
        } catch JSONConfigurationError.rootNotObject {
            return result("gemini-cli", .blocked, .malformedConfiguration)
        } catch {
            return result("gemini-cli", .blocked, blockedReason(error))
        }
    }

    // MARK: Qwen

    private static func reconcileQwen(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        reconcileMarkedJSONHooks(
            at: url, provider: "qwen-code", events: qwenEvents,
            relayInvocation: relayInvocation, onlyDetected: onlyDetected,
            now: now, detected: isDetected(url))
    }

    private static func statusQwen(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        statusMarkedJSONHooks(
            at: url, provider: "qwen-code", events: qwenEvents,
            relayInvocation: relayInvocation, probe: probe, detected: isDetected(url))
    }

    private static func reconcileMarkedJSONHooks(
        at url: URL,
        provider: String,
        events: [String],
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date,
        detected: Bool
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || detected else {
            return result(provider, .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result(provider, .blocked, .socketPathTooLong)
        }
        do {
            var root = try readJSONObject(url)
            if root["disableAllHooks"] as? Bool == true {
                return result(provider, .blocked, .managedPolicy)
            }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result(provider, .blocked, .malformedConfiguration)
            }
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            let invocation = providerFlaggedInvocation(relayInvocation, provider: provider)
            let managedHook: [String: Any] = [
                "name": marker,
                "type": "command",
                "command": invocation.displayCommand,
            ]
            var changed = false
            for event in events {
                let entries = document.entries(for: event)
                var cleaned: [[String: Any]] = []
                var foundCurrent = false
                for var entry in entries {
                    let inner = entry["hooks"] as? [[String: Any]] ?? []
                    let kept = inner.filter {
                        guard $0["name"] as? String == marker else { return true }
                        if !foundCurrent && jsonObjectsEqual($0, managedHook) {
                            foundCurrent = true
                            return true
                        }
                        changed = true
                        return false
                    }
                    if !kept.isEmpty {
                        entry["hooks"] = kept
                        cleaned.append(entry)
                    } else if inner.isEmpty {
                        cleaned.append(entry)
                    } else {
                        changed = true
                    }
                }
                if !foundCurrent {
                    cleaned.append(["matcher": "*", "hooks": [managedHook]])
                    changed = true
                }
                if !jsonArraysEqual(entries, cleaned) {
                    hooks[event] = cleaned
                    changed = true
                }
            }
            guard changed else { return result(provider, .unchanged) }
            root["hooks"] = hooks
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result(provider, .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result(provider, .blocked, .malformedConfiguration)
        } catch {
            return result(provider, .blocked, blockedReason(error))
        }
    }

    private static func statusMarkedJSONHooks(
        at url: URL,
        provider: String,
        events: [String],
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe,
        detected: Bool
    ) -> ProviderIntegrationResult {
        guard detected else { return result(provider, .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result(provider, .blocked, .socketPathTooLong)
        }
        do {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return result(provider, .missing)
            }
            let root = try readJSONObject(url)
            if root["disableAllHooks"] as? Bool == true {
                return result(provider, .blocked, .managedPolicy)
            }
            guard let hooks = root["hooks"] as? [String: Any] else {
                return result(provider, .missing)
            }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(hooks: hooks)
            } catch is HookSchemaValidator.Failure {
                return result(provider, .blocked, .malformedConfiguration)
            }
            let expected = providerFlaggedInvocation(relayInvocation, provider: provider)
                .displayCommand
            let complete = events.allSatisfy { event in
                document.entries(for: event).contains { entry in
                    guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
                    return inner.contains {
                        $0["name"] as? String == marker && $0["command"] as? String == expected
                    }
                }
            }
            guard complete else { return result(provider, .missing) }
            return configuredOrBrokenTarget(
                provider: provider, relayInvocation: relayInvocation, probe: probe)
        } catch JSONConfigurationError.rootNotObject {
            return result(provider, .blocked, .malformedConfiguration)
        } catch {
            return result(provider, .blocked, blockedReason(error))
        }
    }

    // MARK: Cursor

    /// Cursor's user hook file. The four session events are flat command
    /// entries. A missing `~/.cursor` directory is never created.
    private static let cursorEvents = [
        "sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd",
    ]

    private static func reconcileCursor(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected _: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("cursor", .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result("cursor", .blocked, .socketPathTooLong)
        }
        let command = providerFlaggedInvocation(relayInvocation, provider: "cursor").displayCommand
        do {
            let fileExists = FileManager.default.fileExists(atPath: url.path)
            var root = try readJSONObject(url)
            if fileExists {
                if root["version"] != nil, !cursorVersionIsOne(root["version"]) {
                    return result("cursor", .blocked, .malformedConfiguration)
                }
            }
            guard var hooks = cursorHooksObject(root["hooks"], fileExists: fileExists) else {
                return result("cursor", .blocked, .malformedConfiguration)
            }
            var changed = !fileExists || root["version"] == nil
            root["version"] = 1
            for event in cursorEvents {
                let entries = hooks[event] as? [[String: Any]] ?? []
                var kept: [[String: Any]] = []
                var foundCurrent = false
                for entry in entries {
                    guard let existing = entry["command"] as? String,
                        cursorCommandIsManaged(existing)
                    else {
                        kept.append(entry)
                        continue
                    }
                    if !foundCurrent, existing == command {
                        foundCurrent = true
                        kept.append(entry)
                    } else {
                        changed = true
                    }
                }
                if !foundCurrent {
                    kept.append(["command": command])
                    changed = true
                }
                hooks[event] = kept
            }
            guard changed else { return result("cursor", .unchanged) }
            root["hooks"] = hooks
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result("cursor", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("cursor", .blocked, .malformedConfiguration)
        } catch {
            return result("cursor", .blocked, blockedReason(error))
        }
    }

    private static func statusCursor(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("cursor", .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result("cursor", .blocked, .socketPathTooLong)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return result("cursor", .missing)
        }
        do {
            let root = try readJSONObject(url)
            // Only a present version other than 1 is malformed, exactly as in
            // reconcile. An absent version is something reconcile writes, so
            // the file is not configured yet rather than blocked.
            if root["version"] != nil, !cursorVersionIsOne(root["version"]) {
                return result("cursor", .blocked, .malformedConfiguration)
            }
            guard root["version"] != nil else { return result("cursor", .missing) }
            guard let hooks = root["hooks"] as? [String: Any] else {
                return result("cursor", .missing)
            }
            let command = providerFlaggedInvocation(relayInvocation, provider: "cursor").displayCommand
            let complete = cursorEvents.allSatisfy { event in
                let entries = hooks[event] as? [[String: Any]] ?? []
                return entries.contains { ($0["command"] as? String) == command }
            }
            guard complete else { return result("cursor", .missing) }
            return configuredOrBrokenTarget(
                provider: "cursor", relayInvocation: relayInvocation, probe: probe)
        } catch JSONConfigurationError.rootNotObject {
            return result("cursor", .blocked, .malformedConfiguration)
        } catch {
            return result("cursor", .blocked, blockedReason(error))
        }
    }

    /// Removes AISM commands from every event. An event whose array becomes
    /// empty is dropped. `version` and every foreign command stay, and the
    /// file is never deleted.
    private static func uninstallCursor(at url: URL, now: Date) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("cursor", .notDetected) }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return result("cursor", .unchanged)
        }
        do {
            var root = try readJSONObject(url)
            guard var hooks = root["hooks"] as? [String: Any] else {
                return result("cursor", .unchanged)
            }
            var changed = false
            for event in Array(hooks.keys) {
                guard let entries = hooks[event] as? [[String: Any]] else { continue }
                let kept = entries.filter { entry in
                    guard let command = entry["command"] as? String else { return true }
                    return !cursorCommandIsManaged(command)
                }
                guard kept.count != entries.count else { continue }
                changed = true
                if kept.isEmpty {
                    hooks.removeValue(forKey: event)
                } else {
                    hooks[event] = kept
                }
            }
            guard changed else { return result("cursor", .unchanged) }
            root["hooks"] = hooks
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result("cursor", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("cursor", .blocked, .malformedConfiguration)
        } catch {
            return result("cursor", .blocked, blockedReason(error))
        }
    }

    /// `hooks` absent on a new file is an empty object. A present value that
    /// is not an object, or an event value that is not an array of objects,
    /// is malformed and must not be repaired.
    private static func cursorHooksObject(
        _ value: Any?, fileExists: Bool
    ) -> [String: Any]? {
        if value == nil { return [:] }
        guard var hooks = value as? [String: Any] else { return nil }
        for event in cursorEvents {
            guard let existing = hooks[event] else { continue }
            guard let entries = existing as? [[String: Any]] else { return nil }
            hooks[event] = entries
        }
        if !fileExists { return hooks }
        return hooks
    }

    private static func cursorCommandIsManaged(_ command: String) -> Bool {
        command.contains(marker) || commandIsAISMRelay(command)
    }

    /// True only for integer 1. A missing version is not this; the caller
    /// decides whether absence is a fresh file.
    private static func cursorVersionIsOne(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return false }
        return number.int64Value == 1 && number.doubleValue == 1
    }

    // MARK: Muse

    /// Muse never creates a config home. An explicit run and a detected-only
    /// tick share one gate: the settings file or `~/.config/muse` must already
    /// exist, and the `muse` binary must be installed. A leftover directory
    /// without the binary is left untouched. `onlyDetected` is accepted so the
    /// call site matches the other reconcilers; it cannot loosen this gate.
    private static func reconcileMuse(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected _: Bool,
        now: Date,
        executableLookup: (String) -> String?
    ) -> ProviderIntegrationResult {
        let clientDetected = ProviderVersionDetector.isClientDetected(
            provider: "muse-code", executableLookup: executableLookup)
        guard isDetected(url), clientDetected else {
            return result("muse-code", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("muse-code", .blocked, .socketPathTooLong)
        }
        do {
            let fileExists = FileManager.default.fileExists(atPath: url.path)
            var root = try readJSONObject(url)
            if fileExists {
                guard museSchemaVersionIsOne(root["schema_version"]) else {
                    return result("muse-code", .blocked, .malformedConfiguration)
                }
            } else {
                root["schema_version"] = 1
            }
            // `managed_hooks_path` is never read or written. User-level hooks
            // in `hooks` still run alongside a managed file Muse loads itself.
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("muse-code", .blocked, .malformedConfiguration)
            }
            var hooks = root["hooks"] as? [String: Any] ?? [:]
            let invocation = providerFlaggedInvocation(relayInvocation, provider: "muse-code")
            let managedHook = normalizedJSONObject(
                museHandler(command: invocation.displayCommand))
            var changed = !fileExists
            for event in museEvents {
                let entries = document.entries(for: event)
                var cleaned: [[String: Any]] = []
                var foundCurrent = false
                for var entry in entries {
                    let wildcard = entry["matcher"] as? String == "*"
                    let inner = entry["hooks"] as? [[String: Any]] ?? []
                    let kept = inner.filter { hook in
                        guard let command = hook["command"] as? String,
                            commandIsAISMRelay(command)
                        else { return true }
                        if !foundCurrent, wildcard, jsonObjectsEqual(hook, managedHook) {
                            foundCurrent = true
                            return true
                        }
                        changed = true
                        return false
                    }
                    if !kept.isEmpty {
                        entry["hooks"] = kept
                        cleaned.append(entry)
                    } else if inner.isEmpty {
                        cleaned.append(entry)
                    } else {
                        changed = true
                    }
                }
                if !foundCurrent {
                    cleaned.append(["matcher": "*", "hooks": [managedHook]])
                    changed = true
                }
                if !jsonArraysEqual(entries, cleaned) {
                    hooks[event] = cleaned
                    changed = true
                }
            }
            guard changed else { return result("muse-code", .unchanged) }
            root["hooks"] = hooks
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result("muse-code", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("muse-code", .blocked, .malformedConfiguration)
        } catch {
            return result("muse-code", .blocked, blockedReason(error))
        }
    }

    private static func statusMuse(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe,
        executableLookup: (String) -> String?
    ) -> ProviderIntegrationResult {
        let clientDetected = ProviderVersionDetector.isClientDetected(
            provider: "muse-code", executableLookup: executableLookup)
        guard isDetected(url), clientDetected else {
            return result("muse-code", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("muse-code", .blocked, .socketPathTooLong)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return result("muse-code", .missing)
        }
        do {
            let root = try readJSONObject(url)
            guard museSchemaVersionIsOne(root["schema_version"]) else {
                return result("muse-code", .blocked, .malformedConfiguration)
            }
            guard let hooks = root["hooks"] as? [String: Any] else {
                return result("muse-code", .missing)
            }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(hooks: hooks)
            } catch is HookSchemaValidator.Failure {
                return result("muse-code", .blocked, .malformedConfiguration)
            }
            let expected = normalizedJSONObject(
                museHandler(
                    command: providerFlaggedInvocation(relayInvocation, provider: "muse-code")
                        .displayCommand))
            let complete = museEvents.allSatisfy { event in
                document.entries(for: event).contains { entry in
                    guard entry["matcher"] as? String == "*",
                        let inner = entry["hooks"] as? [[String: Any]]
                    else { return false }
                    return inner.contains { jsonObjectsEqual($0, expected) }
                }
            }
            guard complete else { return result("muse-code", .missing) }
            return configuredOrBrokenTarget(
                provider: "muse-code", relayInvocation: relayInvocation, probe: probe)
        } catch JSONConfigurationError.rootNotObject {
            return result("muse-code", .blocked, .malformedConfiguration)
        } catch {
            return result("muse-code", .blocked, blockedReason(error))
        }
    }

    /// Removes AISM relay handlers from every event. An event whose array
    /// becomes empty is dropped, and an empty `hooks` object is dropped with
    /// it. `schema_version` and every other key stay. The file is never deleted.
    private static func uninstallMuse(at url: URL, now: Date) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("muse-code", .notDetected) }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return result("muse-code", .unchanged)
        }
        do {
            var root = try readJSONObject(url)
            guard root["hooks"] != nil else { return result("muse-code", .unchanged) }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("muse-code", .blocked, .malformedConfiguration)
            }
            guard var hooks = root["hooks"] as? [String: Any] else {
                return result("muse-code", .blocked, .malformedConfiguration)
            }
            var changed = false
            for event in Array(hooks.keys) {
                let entries = document.entries(for: event)
                var cleanedEntries: [[String: Any]] = []
                var removedHere = false
                for var entry in entries {
                    let inner = entry["hooks"] as? [[String: Any]] ?? []
                    let kept = inner.filter { hook in
                        guard let command = hook["command"] as? String else { return true }
                        return !commandIsAISMRelay(command)
                    }
                    guard kept.count != inner.count else {
                        cleanedEntries.append(entry)
                        continue
                    }
                    changed = true
                    removedHere = true
                    if kept.isEmpty { continue }
                    entry["hooks"] = kept
                    cleanedEntries.append(entry)
                }
                if cleanedEntries.isEmpty, removedHere {
                    hooks.removeValue(forKey: event)
                } else if removedHere {
                    hooks[event] = cleanedEntries
                }
            }
            guard changed else { return result("muse-code", .unchanged) }
            if hooks.isEmpty {
                root.removeValue(forKey: "hooks")
            } else {
                root["hooks"] = hooks
            }
            let backup = try backUpIfPresent(url, now: now)
            try writeJSON(root, to: url)
            return result("muse-code", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("muse-code", .blocked, .malformedConfiguration)
        } catch {
            return result("muse-code", .blocked, blockedReason(error))
        }
    }

    /// Muse's handler object is a closed set. The AISM marker lives in the
    /// command (`RelayInvocation` / the same basename rule as Claude's
    /// installer), never in a `name` key Muse would reject.
    private static func museHandler(command: String) -> [String: Any] {
        [
            "type": "command",
            "command": command,
            "timeout": 5,
            "statusMessage": "AI Session Monitor",
        ]
    }

    /// Round-trip through JSON so integer fields such as `timeout` compare
    /// equal to the values `readJSONObject` returns.
    private static func normalizedJSONObject(_ object: [String: Any]) -> [String: Any] {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(withJSONObject: object),
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return object
        }
        return parsed
    }

    /// True only for integer 1. Booleans and non-integers are other values:
    /// Muse rejects the file, and AISM does not repair it.
    private static func museSchemaVersionIsOne(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return false }
        return number.int64Value == 1 && number.doubleValue == 1
    }

    // MARK: Antigravity

    /// Antigravity hooks live in `~/.gemini/config/hooks.json`, beside the Gemini
    /// CLI settings file, which this installer never touches. One top-level group
    /// named `aism-session-monitor` carries every managed handler, so removal is
    /// the deletion of that one key and nothing else.
    ///
    /// `PreInvocation` is the working edge and `Stop` carries `fullyIdle`, so both
    /// arrive without a matcher. Only `ask_question` and `ask_permission` raise the
    /// input edge, so those two events are matched to those two tools instead of
    /// every tool call. Antigravity never gets a config directory created for it:
    /// one of its own directories has to be there first.
    static let antigravityEvents = ["SessionStart", "PreInvocation", "Stop"]

    private static let antigravityAskEvents = ["PreToolUse", "PostToolUse"]

    private static let antigravityAskMatcher = "ask_question|ask_permission"

    private static let antigravityDirectoryNames = [
        ".gemini/antigravity", ".gemini/antigravity-ide", ".gemini/antigravity-cli",
    ]

    private static func isDetectedAntigravity(home: URL) -> Bool {
        antigravityDirectoryNames.contains {
            FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
        }
    }

    private static func antigravityGroup(relayInvocation: RelayInvocation) -> [String: Any] {
        let invocation = providerFlaggedInvocation(relayInvocation, provider: "antigravity")
        // Antigravity documents exactly three handler fields: `type`, `command`
        // and `timeout`. Ownership is the group name, so no extra key is written.
        func handler(_ event: String) -> [String: Any] {
            [
                "type": "command",
                "command": RelayInvocation(
                    executable: invocation.executable,
                    arguments: invocation.arguments + ["--hook-event", event]
                ).displayCommand,
            ]
        }
        var group: [String: Any] = ["enabled": true]
        for event in antigravityEvents {
            group[event] = [handler(event)]
        }
        for event in antigravityAskEvents {
            group[event] = [
                [
                    "matcher": antigravityAskMatcher,
                    "hooks": [handler(event)],
                ]
            ]
        }
        return group
    }

    private static func antigravityChannels(
        for outcome: ProviderIntegrationResult,
        home: URL
    ) -> [ProviderChannelHealth] {
        let recoveryAvailable = antigravityDirectoryNames.contains {
            FileManager.default.isReadableFile(atPath: home.appendingPathComponent($0).path)
        }
        return [
            channelHealth(.hooks, from: outcome),
            ProviderChannelHealth(
                channel: .localRecovery,
                state: recoveryAvailable ? .configuredUnverified : .missing),
        ]
    }

    private static func withAntigravityChannels(
        _ outcome: ProviderIntegrationResult,
        home: URL
    ) -> ProviderIntegrationResult {
        var decorated = outcome
        decorated.channels = antigravityChannels(for: outcome, home: home)
        return decorated
    }

    private static func reconcileAntigravity(
        at url: URL,
        statusLineURL: URL,
        home: URL,
        relayInvocation: RelayInvocation,
        onlyDetected _: Bool,
        now: Date,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        guard isDetectedAntigravity(home: home) else {
            return withAntigravityChannels(result("antigravity", .notDetected), home: home)
        }
        if socketPathTooLong(in: relayInvocation) {
            return withAntigravityChannels(
                result("antigravity", .blocked, .socketPathTooLong), home: home)
        }
        // A detected Antigravity home without `~/.gemini/config` gets that
        // directory (0700) from `write`; Gemini CLI `settings.json` is never touched.
        do {
            let bridge = StatusLineInstaller.bridgeExecutable(for: relayInvocation)
            let manageStatusLine = AntigravityStatusLineInstaller.isCLIDetected(home: home)
            if manageStatusLine {
                try AntigravityStatusLineInstaller.validate(settingsURL: statusLineURL, executable: bridge)
            }
            let fileExists = FileManager.default.fileExists(atPath: url.path)
            var root = try readJSONObject(url)
            var merged = antigravityGroup(relayInvocation: relayInvocation)
            var hooksChanged = !fileExists
            if let existing = root[marker] {
                guard let group = existing as? [String: Any] else {
                    return withAntigravityChannels(
                        result("antigravity", .blocked, .malformedConfiguration), home: home)
                }
                // A user who switched the group off keeps it off. Repairing
                // that back to `true` would re-enable hooks behind their back.
                // Preserve any present value that is not a strict JSON true,
                // so `false`, `0` and `"false"` all stay as written.
                if let enabled = group["enabled"], jsonBooleanValue(enabled) != true {
                    merged["enabled"] = enabled
                }
                if !jsonObjectsEqual(
                    normalizedJSONObject(group), normalizedJSONObject(merged))
                {
                    hooksChanged = true
                }
            } else {
                hooksChanged = true
            }
            var backup: URL?
            if hooksChanged {
                root[marker] = merged
                backup = try backUpIfPresent(url, now: now)
                try writeJSON(root, to: url)
            }
            var statusLineChanged = false
            if manageStatusLine {
                let statusLineOutcome = try AntigravityStatusLineInstaller.install(
                    settingsURL: statusLineURL,
                    executable: bridge,
                    now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
                statusLineChanged = statusLineOutcome.changed
                backup = backup ?? statusLineOutcome.backupURL
            }
            let changed = hooksChanged || statusLineChanged
            return withAntigravityChannels(
                result("antigravity", changed ? .configured : .unchanged, backup: backup),
                home: home)
        } catch JSONConfigurationError.rootNotObject,
            StatusLineInstaller.InstallerError.settingsNotAnObject,
            StatusLineInstaller.InstallerError.malformedStatusLine
        {
            return withAntigravityChannels(
                result("antigravity", .blocked, .malformedConfiguration), home: home)
        } catch {
            return withAntigravityChannels(
                result("antigravity", .blocked, blockedReason(error)), home: home)
        }
    }

    private static func statusAntigravity(
        at url: URL,
        statusLineURL: URL,
        home: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetectedAntigravity(home: home) else {
            return withAntigravityChannels(result("antigravity", .notDetected), home: home)
        }
        if socketPathTooLong(in: relayInvocation) {
            return withAntigravityChannels(
                result("antigravity", .blocked, .socketPathTooLong), home: home)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return withAntigravityChannels(result("antigravity", .missing), home: home)
        }
        do {
            let root = try readJSONObject(url)
            guard let group = root[marker] as? [String: Any] else {
                return withAntigravityChannels(result("antigravity", .missing), home: home)
            }
            var actual = group
            var expected = antigravityGroup(relayInvocation: relayInvocation)
            // `enabled` is the user's switch, not part of AISM's shape. A group
            // the user switched off is still an installed group.
            actual.removeValue(forKey: "enabled")
            expected.removeValue(forKey: "enabled")
            guard
                jsonObjectsEqual(
                    normalizedJSONObject(actual), normalizedJSONObject(expected))
            else {
                return withAntigravityChannels(result("antigravity", .missing), home: home)
            }
            if AntigravityStatusLineInstaller.isCLIDetected(home: home) {
                let bridge = StatusLineInstaller.bridgeExecutable(for: relayInvocation)
                switch AntigravityStatusLineInstaller.status(
                    settingsURL: statusLineURL, executable: bridge)
                {
                case .installed:
                    break
                case .missing, .foreign:
                    return withAntigravityChannels(result("antigravity", .missing), home: home)
                case .malformed:
                    return withAntigravityChannels(
                        result("antigravity", .blocked, .malformedConfiguration), home: home)
                case .unreadable:
                    return withAntigravityChannels(
                        result("antigravity", .blocked, .unreadableConfiguration), home: home)
                }
            }
            return withAntigravityChannels(
                configuredOrBrokenTarget(
                    provider: "antigravity", relayInvocation: relayInvocation, probe: probe),
                home: home)
        } catch JSONConfigurationError.rootNotObject {
            return withAntigravityChannels(
                result("antigravity", .blocked, .malformedConfiguration), home: home)
        } catch {
            return withAntigravityChannels(
                result("antigravity", .blocked, blockedReason(error)), home: home)
        }
    }

    /// Removes only the `aism-session-monitor` group. Every foreign group and every
    /// other top-level key stay, and the file is never deleted: the directory
    /// belongs to Antigravity and the file may carry settings AISM does not own.
    private static func uninstallAntigravity(
        at url: URL,
        statusLineURL: URL,
        relayInvocation: RelayInvocation,
        now: Date,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        let hasHooks = isDetected(url)
        let hasStatusLine = FileManager.default.fileExists(atPath: statusLineURL.path)
        guard hasHooks || hasStatusLine else { return result("antigravity", .notDetected) }
        do {
            var changed = false
            var backup: URL?
            if hasStatusLine {
                let bridge = StatusLineInstaller.bridgeExecutable(for: relayInvocation)
                try AntigravityStatusLineInstaller.validate(settingsURL: statusLineURL, executable: bridge)
                let statusLineOutcome = try AntigravityStatusLineInstaller.uninstall(
                    settingsURL: statusLineURL,
                    executable: bridge,
                    now: now,
                    isProduction: isProduction,
                    allowRealProviders: allowRealProviders,
                    realHome: realHome)
                changed = changed || statusLineOutcome.changed
                backup = backup ?? statusLineOutcome.backupURL
            }
            if FileManager.default.fileExists(atPath: url.path) {
                var root = try readJSONObject(url)
                if root[marker] != nil {
                    root.removeValue(forKey: marker)
                    let hooksBackup = try backUpIfPresent(url, now: now)
                    try writeJSON(root, to: url)
                    changed = true
                    backup = backup ?? hooksBackup
                }
            }
            return result("antigravity", changed ? .configured : .unchanged, backup: backup)
        } catch JSONConfigurationError.rootNotObject,
            StatusLineInstaller.InstallerError.settingsNotAnObject,
            StatusLineInstaller.InstallerError.malformedStatusLine
        {
            return result("antigravity", .blocked, .malformedConfiguration)
        } catch {
            return result("antigravity", .blocked, blockedReason(error))
        }
    }

    // MARK: Cline

    private static func reconcileCline(
        hooksDirectory: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date,
        isProduction: Bool,
        allowRealProviders: Bool,
        realHome: URL?
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || ClineHookInstaller.isDetected(hooksDirectory: hooksDirectory) else {
            return result("cline", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("cline", .blocked, .socketPathTooLong)
        }
        do {
            switch try ClineHookInstaller.install(
                hooksDirectory: hooksDirectory,
                relayInvocation: relayInvocation,
                now: now,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            {
            case .changed(let backup):
                return result("cline", .configured, backup: backup)
            case .unchanged:
                return result("cline", .unchanged)
            case .foreign:
                return result("cline", .blocked, .configurationConflict)
            case .missing:
                return result("cline", .missing)
            }
        } catch ClineHookInstaller.InstallerError.unreadable {
            return result("cline", .blocked, .unreadableConfiguration)
        } catch {
            return result("cline", .blocked, blockedReason(error))
        }
    }

    private static func statusCline(
        hooksDirectory: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard ClineHookInstaller.isDetected(hooksDirectory: hooksDirectory) else {
            return result("cline", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("cline", .blocked, .socketPathTooLong)
        }
        switch ClineHookInstaller.status(hooksDirectory: hooksDirectory, relayInvocation: relayInvocation) {
        case .configured:
            return configuredOrBrokenTarget(
                provider: "cline", relayInvocation: relayInvocation, probe: probe)
        case .missing:
            return result("cline", .missing)
        case .blocked:
            return result("cline", .blocked, .configurationConflict)
        case .unchanged, .degraded, .notDetected:
            return result("cline", .missing)
        }
    }

    private static func uninstallCline(
        hooksDirectory: URL,
        isProduction: Bool,
        allowRealProviders: Bool,
        realHome: URL?
    ) -> ProviderIntegrationResult {
        guard ClineHookInstaller.isDetected(hooksDirectory: hooksDirectory) else {
            return result("cline", .notDetected)
        }
        do {
            switch try ClineHookInstaller.uninstall(
                hooksDirectory: hooksDirectory,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            {
            case .changed:
                return result("cline", .configured)
            case .unchanged, .missing:
                return result("cline", .unchanged)
            case .foreign:
                return result("cline", .blocked, .configurationConflict)
            }
        } catch ClineHookInstaller.InstallerError.unreadable {
            return result("cline", .blocked, .unreadableConfiguration)
        } catch {
            return result("cline", .blocked, blockedReason(error))
        }
    }

    // MARK: Droid

    private static func reconcileDroid(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        reconcileMarkedJSONHooks(
            at: url, provider: "droid", events: HookInstaller.managedHookEvents,
            relayInvocation: relayInvocation, onlyDetected: onlyDetected,
            now: now, detected: DroidHookInstaller.isDetected(settingsURL: url))
    }

    private static func statusDroid(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        statusMarkedJSONHooks(
            at: url, provider: "droid", events: HookInstaller.managedHookEvents,
            relayInvocation: relayInvocation, probe: probe,
            detected: DroidHookInstaller.isDetected(settingsURL: url))
    }

    // MARK: Mistral Vibe

    private static func reconcileMistralVibe(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || MistralVibeHookInstaller.isDetected(configURL: url) else {
            return result("mistral-vibe", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("mistral-vibe", .blocked, .socketPathTooLong)
        }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("mistral-vibe", .blocked, .malformedConfiguration)
            }
            let outsideManaged = removingManagedBlock(from: existing)
            if MistralVibeHookInstaller.hasForeignHookConfiguration(outsideManagedBlock: outsideManaged) {
                return result("mistral-vibe", .blocked, .configurationConflict)
            }
            let command = providerFlaggedInvocation(relayInvocation, provider: "mistral-vibe")
                .displayCommand
            let block = MistralVibeHookInstaller.block(
                command: command, blockStart: blockStart, blockEnd: blockEnd)
            let updated = replacingManagedBlock(in: existing, with: block)
            guard updated != existing else { return result("mistral-vibe", .unchanged) }
            let backup = try backUpIfPresent(url, now: now)
            try writeText(updated, to: url)
            return result("mistral-vibe", .configured, backup: backup)
        } catch {
            return result("mistral-vibe", .blocked, blockedReason(error))
        }
    }

    private static func statusMistralVibe(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard MistralVibeHookInstaller.isDetected(configURL: url) else {
            return result("mistral-vibe", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("mistral-vibe", .blocked, .socketPathTooLong)
        }
        do {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return result("mistral-vibe", .missing)
            }
            let existing = try readText(url)
            guard case .valid(let range) = managedRange(in: existing) else {
                return managedRange(in: existing).isMalformed
                    ? result("mistral-vibe", .blocked, .malformedConfiguration)
                    : result("mistral-vibe", .missing)
            }
            let outsideManaged = removingManagedBlock(from: existing)
            if MistralVibeHookInstaller.hasForeignHookConfiguration(outsideManagedBlock: outsideManaged) {
                return result("mistral-vibe", .blocked, .configurationConflict)
            }
            let command = providerFlaggedInvocation(relayInvocation, provider: "mistral-vibe")
                .displayCommand
            let expected = MistralVibeHookInstaller.block(
                command: command, blockStart: blockStart, blockEnd: blockEnd)
            let slice = existing[range].trimmingCharacters(in: .newlines)
            guard slice == expected else { return result("mistral-vibe", .missing) }
            return configuredOrBrokenTarget(
                provider: "mistral-vibe", relayInvocation: relayInvocation, probe: probe)
        } catch {
            return result("mistral-vibe", .blocked, blockedReason(error))
        }
    }

    private static func uninstallMistralVibe(
        at url: URL,
        now: Date
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("mistral-vibe", .notDetected) }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("mistral-vibe", .blocked, .malformedConfiguration)
            }
            let updated = removingManagedBlock(from: existing)
            guard updated != existing else { return result("mistral-vibe", .unchanged) }
            let backup = try backUpIfPresent(url, now: now)
            try writeText(updated, to: url)
            return result("mistral-vibe", .configured, backup: backup)
        } catch {
            return result("mistral-vibe", .blocked, blockedReason(error))
        }
    }

    /// Strict JSON boolean. `NSNumber` bridges `true` to `1`, so the type check
    /// has to come first: a numeric `1` is not `true` here.
    /// `nil` means "not a JSON boolean", never "false".
    private static func jsonBooleanValue(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// A handler is AISM's when its command's executable is the relay binary,
    /// using `RelayInvocation.executableToken(ofDisplayCommand:)` and the same
    /// basename rule as Claude. Tokens come from `StatusLineInstaller.shellTokens`,
    /// which understands the single-quoted form `RelayInvocation` writes.
    /// Trailing `--socket` and `--provider` pairs are flags on that relay, not
    /// a different program.
    private static func commandIsAISMRelay(_ command: String) -> Bool {
        guard let executable = RelayInvocation.executableToken(ofDisplayCommand: command) else {
            return false
        }
        let tokens = StatusLineInstaller.shellTokens(command)
        guard let first = tokens.first,
            URL(fileURLWithPath: first).standardizedFileURL.path == executable
        else {
            return false
        }
        var arguments = Array(tokens.dropFirst())
        while arguments.count >= 2 {
            let flag = arguments[arguments.count - 2]
            if flag == "--socket" || flag == "--provider" {
                arguments.removeLast(2)
            } else {
                break
            }
        }
        let basename = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        switch basename {
        case "aism-relay":
            return arguments.isEmpty
        case "aism", "aisessionmonitor":
            return arguments == ["relay"]
        default:
            return false
        }
    }

    // MARK: OpenCode

    /// Owns one whole file per OpenCode-family client:
    /// `~/.config/opencode/plugins/aism-session-monitor.js` or the same file
    /// under `~/.config/mimocode`. Sibling plugins are foreign and are never
    /// read, rewritten or removed.
    private static func reconcileOpenCode(
        at url: URL,
        home: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date,
        client: OpenCodePluginInstaller.Client = OpenCodePluginInstaller.openCode,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        let provider = client.providerID
        guard !onlyDetected || isDetectedOpenCode(managedFile: url, home: home) else {
            return result(provider, .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result(provider, .blocked, .socketPathTooLong)
        }
        do {
            switch try OpenCodePluginInstaller.install(
                at: url, relayInvocation: relayInvocation, now: now,
                provider: provider,
                isProduction: isProduction, allowRealProviders: allowRealProviders, realHome: realHome)
            {
            case .changed(let backup):
                return result(provider, .configured, backup: backup)
            case .unchanged:
                return result(provider, .unchanged)
            case .foreign:
                // A foreign file at the managed path is a conflict, not an
                // error to repair by overwriting.
                return result(provider, .blocked, .configurationConflict)
            case .missing:
                return result(provider, .missing)
            }
        } catch OpenCodePluginInstaller.InstallerError.unreadable {
            return result(provider, .blocked, .unreadableConfiguration)
        } catch {
            return result(provider, .blocked, blockedReason(error))
        }
    }

    private static func statusOpenCode(
        at url: URL,
        home: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe,
        client: OpenCodePluginInstaller.Client = OpenCodePluginInstaller.openCode
    ) -> ProviderIntegrationResult {
        let provider = client.providerID
        guard isDetectedOpenCode(managedFile: url, home: home) else {
            return result(provider, .notDetected)
        }
        switch OpenCodePluginInstaller.status(
            at: url, relayInvocation: relayInvocation, provider: provider)
        {
        case .configured:
            return configuredOrBrokenTarget(
                provider: provider, relayInvocation: relayInvocation, probe: probe)
        case .missing:
            return result(provider, .missing)
        case .blocked:
            return result(provider, .blocked, .unreadableConfiguration)
        default:
            return result(provider, .missing)
        }
    }

    private static func uninstallOpenCode(
        at url: URL,
        home: URL,
        client: OpenCodePluginInstaller.Client = OpenCodePluginInstaller.openCode,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) -> ProviderIntegrationResult {
        let provider = client.providerID
        guard isDetectedOpenCode(managedFile: url, home: home) else {
            return result(provider, .notDetected)
        }
        do {
            switch try OpenCodePluginInstaller.uninstall(
                at: url,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            {
            case .changed:
                return result(provider, .configured)
            case .unchanged:
                return result(provider, .unchanged)
            case .foreign:
                return result(provider, .blocked, .configurationConflict)
            case .missing:
                return result(provider, .unchanged)
            }
        } catch OpenCodePluginInstaller.InstallerError.unreadable {
            return result(provider, .blocked, .unreadableConfiguration)
        } catch {
            return result(provider, .blocked, blockedReason(error))
        }
    }

    private static func isDetectedOpenCode(managedFile: URL, home: URL) -> Bool {
        FileManager.default.fileExists(atPath: managedFile.path)
            || FileManager.default.fileExists(atPath: home.path)
    }

    // MARK: Grok

    /// Future copies live beside, never inside, Grok's autoload directory.
    /// Historical adjacent copies require a separate reviewed byte-proof inventory.
    public static func grokBackupDirectory(forHome home: URL) -> URL {
        home.appendingPathComponent("aism-hook-backups", isDirectory: true)
    }

    /// Own a dedicated file under `~/.grok/hooks/`. Never rewrite or delete
    /// sibling hook JSON files Grok also discovers from that directory.
    private static func reconcileGrok(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || isDetectedGrok(managedFile: url) else {
            return result("grok", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("grok", .blocked, .socketPathTooLong)
        }
        guard isSafeGrokManagedPath(url) else {
            return result("grok", .blocked, .unreadableConfiguration)
        }
        do {
            try migrateHistoricalGrokBackupsIfNeeded(
                hooksDirectory: url.deletingLastPathComponent(),
                home: grokHome(forManagedFile: url))
            let invocation = providerFlaggedInvocation(relayInvocation, provider: "grok")
            let managedHook: [String: Any] = [
                "name": marker,
                "type": "command",
                "command": invocation.displayCommand,
            ]
            var hooks: [String: Any] = [:]
            for event in grokEvents {
                hooks[event] = [["hooks": [managedHook]]]
            }
            let document: [String: Any] = ["hooks": hooks]
            var backup: URL?
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try readJSONObject(url)
                do {
                    _ = try HookSchemaValidator.validate(root: existing)
                } catch is HookSchemaValidator.Failure {
                    return result("grok", .blocked, .malformedConfiguration)
                }
                if jsonObjectsEqual(existing, document) {
                    return result("grok", .unchanged)
                }
                let archive = try prepareGrokBackupDirectory(forHome: grokHome(forManagedFile: url))
                backup = try backUpIfPresent(url, now: now, backupDirectory: archive)
            }
            try writeJSON(document, to: url)
            return result("grok", .configured, backup: backup)
        } catch JSONConfigurationError.rootNotObject {
            return result("grok", .blocked, .malformedConfiguration)
        } catch {
            return result("grok", .blocked, blockedReason(error))
        }
    }

    private static func migrateHistoricalGrokBackupsIfNeeded(
        hooksDirectory: URL,
        home: URL
    ) throws {
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: hooksDirectory, includingPropertiesForKeys: nil)
        else { return }
        var candidates: [(source: URL, data: Data)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasSuffix(".json"),
                name.hasPrefix("\(marker).aism-backup-") || name.hasPrefix("\(marker).backup-"),
                let attributes = try? FileManager.default.attributesOfItem(atPath: entry.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let data = try? Data(contentsOf: entry),
                let text = String(data: data, encoding: .utf8),
                text.contains(marker)
            else { continue }
            candidates.append((entry, data))
        }
        guard !candidates.isEmpty else { return }
        let archive = try prepareGrokBackupDirectory(forHome: home)
        for item in candidates {
            try write(item.data, to: archive.appendingPathComponent(item.source.lastPathComponent))
            try FileManager.default.removeItem(at: item.source)
        }
    }

    private static func statusGrok(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetectedGrok(managedFile: url) else {
            return result("grok", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("grok", .blocked, .socketPathTooLong)
        }
        do {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return result("grok", .missing)
            }
            let root = try readJSONObject(url)
            guard root["hooks"] != nil else {
                return result("grok", .missing)
            }
            let document: HookSchemaValidator.Document
            do {
                document = try HookSchemaValidator.validate(root: root)
            } catch is HookSchemaValidator.Failure {
                return result("grok", .blocked, .malformedConfiguration)
            }
            let expected = providerFlaggedInvocation(relayInvocation, provider: "grok")
                .displayCommand
            let complete = grokEvents.allSatisfy { event in
                document.entries(for: event).contains { entry in
                    guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
                    return inner.contains {
                        $0["name"] as? String == marker
                            && $0["command"] as? String == expected
                    }
                }
            }
            guard complete else { return result("grok", .missing) }
            return configuredOrBrokenTarget(
                provider: "grok", relayInvocation: relayInvocation, probe: probe)
        } catch JSONConfigurationError.rootNotObject {
            return result("grok", .blocked, .malformedConfiguration)
        } catch {
            return result("grok", .blocked, blockedReason(error))
        }
    }

    private static func isDetectedGrok(managedFile: URL) -> Bool {
        let hooksDirectory = managedFile.deletingLastPathComponent()
        let grokHome = grokHome(forManagedFile: managedFile)
        return FileManager.default.fileExists(atPath: managedFile.path)
            || FileManager.default.fileExists(atPath: hooksDirectory.path)
            || FileManager.default.fileExists(atPath: grokHome.path)
    }

    private static func grokHome(forManagedFile url: URL) -> URL {
        url.deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Refuse a symlink at the managed file or on the path Grok would autoload.
    private static func isSafeGrokManagedPath(_ url: URL) -> Bool {
        let paths = [url, url.deletingLastPathComponent(), grokHome(forManagedFile: url)]
        for path in paths {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
                attributes[.type] as? FileAttributeType == .typeSymbolicLink
            {
                return false
            }
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            return attributes[.type] as? FileAttributeType == .typeRegular
        }
        return true
    }

    private static func prepareGrokBackupDirectory(forHome home: URL) throws -> URL {
        let archive = grokBackupDirectory(forHome: home)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: archive.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                let mode = attributes[.posixPermissions] as? NSNumber,
                mode.intValue & 0o077 == 0
            else {
                throw BackupArchiveError.unsafeDirectory
            }
        } else {
            try FileManager.default.createDirectory(
                at: archive, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        return archive
    }

    // MARK: Kimi

    private static func reconcileKimi(
        at url: URL,
        relayInvocation: RelayInvocation,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || isDetected(url) else {
            return result("kimi-code", .notDetected)
        }
        if socketPathTooLong(in: relayInvocation) {
            return result("kimi-code", .blocked, .socketPathTooLong)
        }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("kimi-code", .blocked, .malformedConfiguration)
            }
            let invocation = providerFlaggedInvocation(relayInvocation, provider: "kimi-code")
            let block = kimiBlock(command: invocation.displayCommand)
            let updated = replacingManagedBlock(in: existing, with: block)
            guard updated != existing else { return result("kimi-code", .unchanged) }
            let backup = try backUpIfPresent(url, now: now)
            try writeText(updated, to: url)
            return result("kimi-code", .configured, backup: backup)
        } catch {
            return result("kimi-code", .blocked, blockedReason(error))
        }
    }

    private static func statusKimi(
        at url: URL,
        relayInvocation: RelayInvocation,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isDetected(url) else { return result("kimi-code", .notDetected) }
        if socketPathTooLong(in: relayInvocation) {
            return result("kimi-code", .blocked, .socketPathTooLong)
        }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("kimi-code", .blocked, .malformedConfiguration)
            }
            let invocation = providerFlaggedInvocation(relayInvocation, provider: "kimi-code")
            guard existing.contains(kimiBlock(command: invocation.displayCommand)) else {
                return result("kimi-code", .missing)
            }
            return configuredOrBrokenTarget(
                provider: "kimi-code", relayInvocation: relayInvocation, probe: probe)
        } catch {
            return result("kimi-code", .blocked, blockedReason(error))
        }
    }

    // MARK: Codex hooks + OTel

    private static func reconcileCodex(
        configURL: URL,
        hooksURL: URL,
        relayInvocation: RelayInvocation,
        otlp: OTLPInstallConfiguration?,
        onlyDetected: Bool,
        now: Date
    ) -> ProviderIntegrationResult {
        guard !onlyDetected || isCodexDetected(configURL: configURL) else {
            return undetectedCodex()
        }
        let hooks: ProviderIntegrationResult
        if socketPathTooLong(in: relayInvocation) {
            hooks = result("codex", .blocked, .socketPathTooLong)
        } else {
            do {
                let outcome = try CodexHookInstaller.repair(
                    hooksURL: hooksURL,
                    configURL: configURL,
                    relayInvocation: relayInvocation,
                    now: now)
                hooks = result(
                    "codex", outcome.changed ? .configured : .unchanged,
                    backup: outcome.backupURL)
            } catch CodexHookInstaller.InstallerError.hooksDisabled {
                hooks = result("codex", .blocked, .managedPolicy)
            } catch CodexHookInstaller.InstallerError.rootNotAnObject,
                CodexHookInstaller.InstallerError.malformedHooks,
                CodexHookInstaller.InstallerError.malformedFeaturesSetting
            {
                hooks = result("codex", .blocked, .malformedConfiguration)
            } catch {
                hooks = result("codex", .blocked, blockedReason(error))
            }
        }
        let telemetry = reconcileCodexOTel(at: configURL, otlp: otlp, now: now)
        return applyingOwnerOnlyModes(
            to: aggregateCodex(hooks: hooks, telemetry: telemetry, configURL: configURL),
            configURL: configURL, hooksURL: hooksURL, repair: true)
    }

    private static func reconcileCodexOTel(
        at url: URL,
        otlp: OTLPInstallConfiguration?,
        now: Date
    ) -> ProviderIntegrationResult {
        guard let otlp else {
            // No live receiver: a block left behind would point Codex at a
            // port another process may own, with a token nobody serves.
            let removal = removeManagedCodexBlock(at: url, now: now)
            guard removal.state != .blocked else { return removal }
            return result("codex", .missing, .receiverUnavailable, backup: removal.backupURL)
        }
        guard otlp.isSafeLoopback else { return result("codex", .blocked, .unsafeReceiver) }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("codex", .blocked, .malformedConfiguration)
            }
            let withoutManaged = removingManagedBlock(from: existing)
            if containsTOMLTable("otel", in: withoutManaged) {
                return result("codex", .blocked, .configurationConflict)
            }
            let block = codexBlock(otlp)
            let updated = replacingManagedBlock(in: existing, with: block)
            guard updated != existing else { return result("codex", .unchanged) }
            // Back up only the user-owned portion. A previous AISM-managed
            // block contains the local receiver bearer token and must never
            // be copied into backup artifacts.
            let backup = try backUpIfPresent(
                url, now: now, replacementData: Data(withoutManaged.utf8))
            try writeText(updated, to: url)
            return result("codex", .configured, backup: backup)
        } catch {
            return result("codex", .blocked, blockedReason(error))
        }
    }

    private static func statusCodex(
        configURL: URL,
        hooksURL: URL,
        relayInvocation: RelayInvocation,
        otlp: OTLPInstallConfiguration?,
        probe: (String) -> ExecutableProbe
    ) -> ProviderIntegrationResult {
        guard isCodexDetected(configURL: configURL) else {
            return undetectedCodex()
        }
        let hooks: ProviderIntegrationResult
        if socketPathTooLong(in: relayInvocation) {
            hooks = result("codex", .blocked, .socketPathTooLong)
        } else {
            switch CodexHookInstaller.status(
                hooksURL: hooksURL,
                configURL: configURL,
                relayInvocation: relayInvocation)
            {
            case .complete:
                hooks = configuredOrBrokenTarget(
                    provider: "codex",
                    relayInvocation: relayInvocation,
                    probe: probe)
            case .missing, .partial:
                hooks = result("codex", .missing)
            case .disabledGlobally:
                hooks = result("codex", .blocked, .managedPolicy)
            case .malformed:
                hooks = result("codex", .blocked, .malformedConfiguration)
            case .unreadable:
                hooks = result("codex", .blocked, .unreadableConfiguration)
            }
        }
        let telemetry = statusCodexOTel(at: configURL, otlp: otlp)
        return applyingOwnerOnlyModes(
            to: aggregateCodex(hooks: hooks, telemetry: telemetry, configURL: configURL),
            configURL: configURL, hooksURL: hooksURL, repair: false)
    }

    private static func statusCodexOTel(
        at url: URL,
        otlp: OTLPInstallConfiguration?
    ) -> ProviderIntegrationResult {
        guard let otlp else { return result("codex", .missing, .receiverUnavailable) }
        guard otlp.isSafeLoopback else { return result("codex", .blocked, .unsafeReceiver) }
        do {
            let existing = try readText(url)
            guard !managedRange(in: existing).isMalformed else {
                return result("codex", .blocked, .malformedConfiguration)
            }
            let withoutManaged = removingManagedBlock(from: existing)
            if containsTOMLTable("otel", in: withoutManaged) {
                return result("codex", .blocked, .configurationConflict)
            }
            return result(
                "codex",
                existing.contains(codexBlock(otlp)) ? .configured : .missing)
        } catch {
            return result("codex", .blocked, blockedReason(error))
        }
    }

    private static func aggregateCodex(
        hooks: ProviderIntegrationResult,
        telemetry: ProviderIntegrationResult,
        configURL: URL
    ) -> ProviderIntegrationResult {
        let hooksUsable = hooks.state == .configured || hooks.state == .unchanged
        let telemetryUsable = telemetry.state == .configured || telemetry.state == .unchanged
        var aggregate: ProviderIntegrationResult
        if hooksUsable && telemetryUsable {
            let changed = hooks.state == .configured || telemetry.state == .configured
            aggregate = result(
                "codex", changed ? .configured : .unchanged,
                backup: hooks.backupURL ?? telemetry.backupURL)
        } else if hooksUsable || telemetryUsable {
            let unavailable = hooksUsable ? telemetry : hooks
            aggregate = result(
                "codex", .degraded, unavailable.reason,
                backup: hooks.backupURL ?? telemetry.backupURL)
        } else {
            let blocked = [hooks, telemetry].first { $0.state == .blocked }
            aggregate = result(
                "codex", blocked == nil ? .missing : .blocked,
                blocked?.reason ?? hooks.reason)
        }
        let sessions = configURL.deletingLastPathComponent()
            .appendingPathComponent("sessions")
        aggregate.channels = [
            channelHealth(.hooks, from: hooks),
            channelHealth(.otel, from: telemetry),
            ProviderChannelHealth(
                channel: .controlledRuntime,
                state: .unavailable),
            ProviderChannelHealth(
                channel: .localRecovery,
                state: FileManager.default.isReadableFile(atPath: sessions.path)
                    ? .configuredUnverified : .missing),
            ProviderChannelHealth(
                channel: .processLiveness,
                state: FileManager.default.isExecutableFile(atPath: "/usr/sbin/lsof")
                    ? .configuredUnverified : .unavailable),
        ]
        return aggregate
    }

    private static func channelHealth(
        _ channel: ProviderIntegrationChannel,
        from result: ProviderIntegrationResult
    ) -> ProviderChannelHealth {
        let state: ProviderChannelState
        switch result.state {
        case .configured, .unchanged: state = .configuredUnverified
        case .missing, .notDetected: state = .missing
        case .degraded: state = .degraded
        case .blocked: state = .blocked
        }
        return ProviderChannelHealth(
            channel: channel,
            state: state,
            reason: result.reason)
    }

    /// `config.toml` holds the receiver token and `hooks.json` the relay
    /// command, so a usable Codex integration whose files or directory are
    /// open to other users is degraded, not configured. With `repair` the
    /// modes are narrowed first; status passes false and only reads. A
    /// blocked or missing result keeps its own, more specific reason; an
    /// already degraded one takes `unsafePermissions` as its aggregate reason,
    /// while each channel keeps its own. An unchanged result whose modes had
    /// to be narrowed reports `configured`.
    static func applyingOwnerOnlyModes(
        to aggregate: ProviderIntegrationResult, configURL: URL, hooksURL: URL,
        repair: Bool, owner: uid_t = getuid()
    ) -> ProviderIntegrationResult {
        guard [.configured, .unchanged, .degraded].contains(aggregate.state) else {
            return aggregate
        }
        // Every object is checked (and repaired) even after the first failure.
        let checks = [
            OwnerOnlyModes.ensure(
                configURL.deletingLastPathComponent(), kind: .directory,
                repair: repair, owner: owner),
            OwnerOnlyModes.ensure(configURL, kind: .file, repair: repair, owner: owner),
            OwnerOnlyModes.ensure(hooksURL, kind: .file, repair: repair, owner: owner),
        ]
        guard checks.contains(.unsafe) else {
            // A narrowed mode is a repair even when no content changed, so the
            // audit history and the health refresh see it.
            guard aggregate.state == .unchanged, checks.contains(.repaired) else {
                return aggregate
            }
            var repaired = aggregate
            repaired.state = .configured
            repaired.modeRepairOnly = true
            return repaired
        }
        var degraded = aggregate
        degraded.state = .degraded
        degraded.reason = .unsafePermissions
        degraded.channels = aggregate.channels.map { health in
            guard [.hooks, .otel].contains(health.channel),
                health.state == .configuredUnverified
            else { return health }
            var narrowed = health
            narrowed.state = .degraded
            narrowed.reason = .unsafePermissions
            return narrowed
        }
        return degraded
    }

    private static func undetectedCodex() -> ProviderIntegrationResult {
        var value = result("codex", .notDetected)
        value.channels = [
            ProviderChannelHealth(channel: .hooks, state: .missing),
            ProviderChannelHealth(channel: .otel, state: .missing),
            ProviderChannelHealth(channel: .controlledRuntime, state: .unavailable),
            ProviderChannelHealth(channel: .localRecovery, state: .missing),
            ProviderChannelHealth(channel: .processLiveness, state: .unavailable),
        ]
        return value
    }

    // MARK: File helpers

    private enum ManagedRange {
        case none
        case valid(Range<String.Index>)
        case malformed

        var isMalformed: Bool {
            if case .malformed = self { return true }
            return false
        }
    }

    private static func managedRange(in text: String) -> ManagedRange {
        let starts = text.ranges(of: blockStart)
        let ends = text.ranges(of: blockEnd)
        guard starts.count == ends.count else { return .malformed }
        guard let start = starts.first, let end = ends.first else { return .none }
        guard starts.count == 1, start.lowerBound < end.lowerBound else { return .malformed }
        var upper = end.upperBound
        if upper < text.endIndex, text[upper] == "\n" {
            upper = text.index(after: upper)
        }
        return .valid(start.lowerBound..<upper)
    }

    private static func replacingManagedBlock(in text: String, with block: String) -> String {
        switch managedRange(in: text) {
        case .valid(let range):
            return text.replacingCharacters(in: range, with: block + "\n")
        case .none:
            let prefix = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
            return prefix + (prefix.isEmpty ? "" : "\n") + block + "\n"
        case .malformed:
            return text
        }
    }

    private static func removingManagedBlock(from text: String) -> String {
        guard case .valid(let range) = managedRange(in: text) else { return text }
        return text.replacingCharacters(in: range, with: "")
    }

    private static func kimiBlock(command: String) -> String {
        ([blockStart]
            + kimiEvents.flatMap { event in
                [
                    "[[hooks]]",
                    "event = \(tomlString(event))",
                    "command = \(tomlString(command))",
                    "timeout = 5",
                    "",
                ]
            } + [blockEnd]).joined(separator: "\n")
    }

    private static func codexBlock(_ config: OTLPInstallConfiguration) -> String {
        [
            blockStart,
            "[otel]",
            "environment = \"local\"",
            "exporter = { otlp-http = { endpoint = \(tomlString(config.endpoint.absoluteString)), protocol = \"binary\", headers = { Authorization = \(tomlString("Bearer \(config.bearerToken)")) } } }",
            "log_user_prompt = false",
            blockEnd,
        ].joined(separator: "\n")
    }

    private static func containsTOMLTable(_ table: String, in text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespaces) == "[\(table)]"
        }
    }

    private static func tomlString(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    private enum JSONConfigurationError: Error {
        case rootNotObject
    }

    private static func readJSONObject(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JSONConfigurationError.rootNotObject
        }
        return root
    }

    private static func readText(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try write(data, to: url)
    }

    private static func writeText(_ text: String, to url: URL) throws {
        try write(Data(text.utf8), to: url)
    }

    private static func write(_ data: Data, to url: URL) throws {
        try OwnerOnlyModes.write(data, to: url)
    }

    /// The reason a failed read or write reports. A write target AISM refuses
    /// (a dangling link, or a link to a file of another user) is a permission
    /// problem, not an unreadable file.
    static func blockedReason(_ error: Error) -> ProviderConfigurationReason {
        if error is DevelopmentIsolationGuard.IsolationError {
            return .developmentIsolation
        }
        return error as? OwnerOnlyModes.WriteError == .unsafeTarget
            ? .unsafePermissions : .unreadableConfiguration
    }

    private enum BackupArchiveError: Error {
        case unsafeDirectory
    }

    private static func backUpIfPresent(
        _ url: URL,
        now: Date,
        replacementData: Data? = nil,
        backupDirectory: URL? = nil
    ) throws -> URL? {
        try ManagedBackup.write(
            for: url, now: now, replacementData: replacementData,
            backupDirectory: backupDirectory)
    }

    private static func isDetected(_ configURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: configURL.path)
            || FileManager.default.fileExists(
                atPath: configURL.deletingLastPathComponent().path)
    }

    private static func isCodexDetected(configURL: URL) -> Bool {
        if isDetected(configURL) { return true }
        let configuredRoot = configURL.deletingLastPathComponent()
            .deletingLastPathComponent().standardizedFileURL
        let actualHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        guard configuredRoot == actualHome else { return false }
        return ProviderVersionDetector.executablePath(named: "codex") != nil
    }

    private static func result(
        _ provider: String,
        _ state: ProviderConfigurationState,
        _ reason: ProviderConfigurationReason = .none,
        backup: URL? = nil
    ) -> ProviderIntegrationResult {
        ProviderIntegrationResult(
            provider: provider,
            state: state,
            reason: reason,
            backupFileName: backup?.lastPathComponent,
            backupURL: backup,
            capabilities: capabilities(for: provider))
    }

    private static func capabilities(for provider: String) -> [String] {
        switch provider {
        case "claude-code":
            return ["native-hooks", "otel", "local-recovery"]
        case "codex":
            return ["native-hooks", "otel", "local-recovery", "controlled-runtime"]
        case "gemini-cli":
            return ["native-hooks", "otel"]
        case "grok":
            return ["native-hooks", "local-recovery"]
        case "kimi-code":
            return ["native-hooks", "local-recovery", "controlled-runtime"]
        case "qwen-code":
            return ["native-hooks", "local-recovery"]
        case "opencode", "mimo-code":
            return ["native-hooks"]
        case "muse-code", "cursor", "antigravity", "cline", "droid", "mistral-vibe":
            return ["native-hooks"]
        default:
            return []
        }
    }

    private static func jsonArraysEqual(
        _ lhs: [[String: Any]],
        _ rhs: [[String: Any]]
    ) -> Bool {
        NSArray(array: lhs).isEqual(to: rhs)
    }

    private static func jsonObjectsEqual(
        _ lhs: [String: Any],
        _ rhs: [String: Any]
    ) -> Bool {
        NSDictionary(dictionary: lhs).isEqual(to: rhs)
    }
}

private extension String {
    func ranges(of needle: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var cursor = startIndex
        while cursor < endIndex,
            let range = range(of: needle, range: cursor..<endIndex)
        {
            result.append(range)
            cursor = range.upperBound
        }
        return result
    }
}
