import Foundation
import DomainCore
import Persistence
import SessionStoreKit
import RelayKit
import HookContract
import ServerKit
import InstallerKit
import ServerHost
import AppKitUI
import AdapterCore
import CorrelationCore
import AccessibilityKit
import LifecycleKit
import SessionSourceKit
import OTLPKit
import UIModel
import AppCore

/// The environment this binary runs as, and every default that follows from
/// it. An unbundled `.build` or `swift run` binary is development: its
/// defaults never point at the installed app's socket, data root, provider
/// configuration, preference domain or Keychain service. Explicit flags win.
///
/// `AISM_ENVIRONMENT=test` needs `AISM_TEST_ROOT`; without an absolute root
/// the process exits before it resolves a single path, so a misconfigured test
/// launch can never fall through to the home.
let appEnvironment = AppEnvironment.resolve(
    bundle: .main, environment: ProcessInfo.processInfo.environment)
let environmentPaths: EnvironmentPaths
do {
    let processEnvironment = ProcessInfo.processInfo.environment
    environmentPaths = try EnvironmentPaths.make(
        appEnvironment,
        home: FileManager.default.homeDirectoryForCurrentUser,
        testRoot: appEnvironment == .test ? try EnvironmentPaths.testRoot(environment: processEnvironment) : nil)
} catch {
    FileHandle.standardError.write(Data("aism: \(error.localizedDescription)\n".utf8))
    exit(2)
}

func flagValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func label(for activity: ActivityState) -> String {
    switch activity {
    case .working: return "working"
    case .needsInput(let reason): return "needsInput(\(reason.rawValue))"
    case .turnFinished: return "turnFinished"
    case .idle: return "idle"
    case .error: return "error"
    case .unknown: return "unknown"
    }
}

func label(for coverage: ProviderDescriptor.Coverage) -> String {
    switch coverage {
    case .lifecycleHooks: return "lifecycle-hooks"
    case .turnCompletionOnly: return "turn-completion-only"
    case .externalEventsOnly: return "external-events-only"
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("aism: \(message)\n".utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--allow-real-providers") {
    DevelopmentIsolationGuard.enableRealProvidersFromCLI()
}
let socketPath = flagValue("--socket", in: arguments) ?? environmentPaths.socketPath
let stateURL =
    flagValue("--state", in: arguments).map(URL.init(fileURLWithPath:))
    ?? environmentPaths.stateURL
let settingsURL =
    flagValue("--settings", in: arguments).map(URL.init(fileURLWithPath:))
    ?? environmentPaths.claudeSettingsURL
let preferencesSuiteName = flagValue("--preferences-suite", in: arguments)
let legacyPreferencesSuiteName = flagValue("--legacy-preferences-suite", in: arguments)
let preferencesFileURL = flagValue("--preferences-file", in: arguments)
    .map(URL.init(fileURLWithPath:))
let legacyPreferencesFileURL = flagValue("--legacy-preferences-file", in: arguments)
    .map(URL.init(fileURLWithPath:))
let providerHomeURL =
    flagValue("--provider-home", in: arguments)
    .map(URL.init(fileURLWithPath:)) ?? environmentPaths.providerHome
let otlpPort =
    flagValue("--otlp-port", in: arguments)
    .flatMap(UInt16.init) ?? environmentPaths.otlpDefaultPort

let usageText = """
    usage: aism <command> [options]

    environment: \(appEnvironment.rawValue) (\(environmentPaths.displayName)); the defaults
                 below follow it, explicit options win. An unbundled binary is always
                 development; only AISM_ENVIRONMENT=test changes that, and it needs
                 AISM_TEST_ROOT set to an absolute directory.
                 Without a preference option an unbundled process keeps its
                 preferences in \(environmentPaths.unbundledPreferencesFile?.path ?? "its own domain").

    commands:
      app               launch the menu-bar app (also with no command)
      relay             read one hook payload from stdin and forward it
      emit              send one explicit, content-free provider lifecycle event
      self-test         verify the local Unix-socket receiver without creating a session
      doctor            read-only installation self-check; exit 0 only when every check passes
      tracking          provider tracking status/self-test/shadow/hosts/nav-capture/resolve
      launch            run the controlled Codex app-server or Kimi ACP mode
      serve             run the headless receiver
      status            print current sessions
      state-compatibility verify that this build can safely open --state
      providers         list supported provider adapters and coverage
      sources           show what the local session sources see right now
      install-hooks     add relay hooks and the status-line bridge to Claude Code settings
      uninstall-hooks   remove relay hooks and the status-line bridge from Claude Code settings
      statusline        Claude Code status-line bridge (reads session JSON on stdin)
      help              print this text (also --help, -h)

    options:
      --socket PATH        unix socket (default: \(environmentPaths.socketPath))
      --state PATH         state file (default: \(environmentPaths.stateURL.path))
      --settings PATH      Claude settings (default: \(environmentPaths.claudeSettingsURL.path))
      --preferences-file PATH isolated app preferences in a plist file (absolute path);
                            never touches ~/Library/Preferences
      --legacy-preferences-file PATH isolated legacy CLI preferences file
      --preferences-suite ID app preference suite for packaged-bundle acceptance only;
                            must start with aism.sandbox. and lands in ~/Library/Preferences
      --legacy-preferences-suite ID legacy CLI suite, same prefix rule
      --provider-home PATH provider configuration root (default: \(environmentPaths.providerHome.path))
      --allow-real-providers allow a non-production build to modify provider files
                            inside the real user home directory
      --otlp-port PORT      loopback OTLP/HTTP port (default: \(environmentPaths.otlpDefaultPort); 0 disables it)
      --no-local-sources   ignore the providers' own session files; hooks only
      --relay-command CMD  hook command to install (default: the stable relay copy
                            beside the socket, synced from this bundle)
      --codex-hook-response print Codex' required empty JSON hook response
      --provider ID        claude-code, codex, gemini-cli, grok, kimi-code,
                            qwen-code, opencode, mimo-code, muse-code, cursor,
                            antigravity, cline, kilo-code, droid, deepseek, glm,
                            llama, or mistral-vibe
      --session ID         provider session ID for emit
      --event EVENT        start, working, permission, needs-input, finished,
                            permission-resolved, interrupt, error, cwd-changed, or ended
      --cwd PATH           current working directory for emit
      --workspace-root PATH stable project/worktree root for emit
      --model ID           structured model identifier for emit (carried only for
                            providers with a verified model producer contract)
    """

let stableRelay = StableRelay.beside(socketPath: socketPath)

/// - Parameter syncingStableCopy: false for read-only commands (`status`,
///   `tracking`, `uninstall-hooks`). They report the copy if it exists but
///   never write one: a status query must not install a binary into the
///   user's home, and the test suite reached the real home that way.
func relayInvocationForCurrentBinary(syncingStableCopy: Bool = true) -> RelayInvocation {
    let executable = URL(fileURLWithPath: CurrentExecutablePath.live())
    let relay = executable.deletingLastPathComponent()
        .appendingPathComponent("aism-relay")
    // Always carry an explicit --socket so installed hooks never depend on an
    // implicit default path. Overlong paths are reported by install/uninstall
    // guards and by provider reconcile/status as .socketPathTooLong.
    //
    // Hooks name the stable copy, never the bundle: a moved, rebuilt or
    // deleted bundle must not take every provider hook down with it.
    let stableAvailable =
        syncingStableCopy
        ? stableRelay.sync(source: relay) != .unavailable
        : stableRelay.isUsable
    if stableAvailable {
        return RelayInvocation(
            executable: stableRelay.destination.path,
            arguments: ["--socket", socketPath])
    }
    if FileManager.default.isExecutableFile(atPath: relay.path) {
        return RelayInvocation(
            executable: relay.path,
            arguments: ["--socket", socketPath])
    }
    // One-version compatibility for unpackaged/development installs.
    return RelayInvocation(
        executable: executable.path,
        arguments: ["relay", "--socket", socketPath])
}

func providerPaths() -> ProviderConfigurationPaths {
    ProviderConfigurationPaths(root: providerHomeURL, claude: settingsURL)
}

/// Builds the fail-closed union used by every CLI path. An explicitly named
/// suite is isolated and never falls back to a real machine domain.
///
/// This binary is also the app executable inside the bundle, so it must use
/// the same resolution the app does: from within the bundle, the product's own
/// domain is reachable only through `.standard`, never as a named suite.
/// Exits 2 before any store opens when a preference argument is unusable:
/// a suite outside the `aism.sandbox.` prefix, a relative file, or a mix of
/// file and suite (see `PreferenceSuiteNamePolicy`).
if let reason = PreferenceSuiteNamePolicy.refusal(arguments: arguments) {
    FileHandle.standardError.write(Data("aism: \(reason)\n".utf8))
    exit(2)
}

let resolvedPreferences = SettingsStore.persisted(
    requestedSuite: preferencesSuiteName,
    legacySuite: legacyPreferencesSuiteName,
    requestedFile: preferencesFileURL,
    legacyFile: legacyPreferencesFileURL,
    ownBundleIdentifier: Bundle.main.bundleIdentifier,
    productDomain: environmentPaths.preferencesDomain,
    legacyDomain: environmentPaths.legacyPreferencesDomain,
    unbundledPreferencesFile: environmentPaths.unbundledPreferencesFile)

let decisionPreferenceDomainName = resolvedPreferences.recordingDomainName

func persistedSettingsStore() -> SettingsStore? {
    resolvedPreferences.recordingDomainAvailable ? resolvedPreferences.store : nil
}

func unreadablePreferencesMessage(domain: String) -> String {
    "cannot open preference domain '\(domain)'; no fallback domain was used"
}

/// Exits 2 before anything is written when a sandboxed call would still
/// write the real preference domain (see `PreferenceWriteSandboxPolicy`).
func refuseUnsandboxedPreferenceWrite(command: String) {
    guard
        let reason = PreferenceWriteSandboxPolicy.refusal(
            command: command, arguments: arguments)
    else { return }
    FileHandle.standardError.write(Data("aism: \(reason)\n".utf8))
    exit(2)
}

func reportPreferenceWrite(legacyIndices: [Int] = []) {
    let legacyNames = legacyIndices.compactMap {
        resolvedPreferences.legacyDomainNames.indices.contains($0)
            ? resolvedPreferences.legacyDomainNames[$0] : nil
    }
    for domain in [decisionPreferenceDomainName] + legacyNames {
        FileHandle.standardError.write(
            Data(
                "aism: preferences written to domain '\(domain)'\n".utf8))
    }
}

var otlpTokenURL: URL {
    stateURL.deletingLastPathComponent().appendingPathComponent("otlp-install-token")
}

/// The token file exists only while a receiver holds the port (or after a
/// crash, until the next start deletes it before its bind), so a missing file
/// means no live receiver and the reconcile takes the managed block out.
func currentOTLPInstallConfiguration() -> OTLPInstallConfiguration? {
    guard
        let token = OTLPCredentialStore.load(at: otlpTokenURL),
        otlpPort > 0,
        let endpoint = URL(string: "http://127.0.0.1:\(otlpPort)/v1/logs")
    else {
        return nil
    }
    return OTLPInstallConfiguration(endpoint: endpoint, bearerToken: token)
}

/// Says what a repair actually did. "Dropped", "sanitized" and "capped" are
/// different losses: one costs a whole invalid session, one a metadata field,
/// one a valid but oldest ended/stale session beyond the cap. Reporting any
/// of them as another would misstate the damage.
func repairReport(dropped: [String], sanitized: [String], capped: [String] = []) -> String {
    var parts: [String] = []
    if !dropped.isEmpty {
        parts.append("\(dropped.count) invalid session(s) dropped")
    }
    if !sanitized.isEmpty {
        parts.append("\(sanitized.count) session(s) with unusable model identity sanitized")
    }
    if !capped.isEmpty {
        parts.append(
            "\(capped.count) oldest ended or stale session(s) evicted "
                + "(cap \(SessionCapPolicy.maxSessions))")
    }
    guard !parts.isEmpty else { return "" }
    return "aism: recovery: \(parts.joined(separator: ", ")), rest kept\n"
}

func loadDisplayState(reference: Date) -> MonitorState {
    var state: MonitorState
    switch FileStateStore(fileURL: stateURL).inspect() {
    case .ok(let loaded): state = loaded
    case .repaired(let loaded, let dropped, let sanitized, let capped):
        FileHandle.standardError.write(
            Data(
                repairReport(dropped: dropped, sanitized: sanitized, capped: capped).utf8))
        state = loaded
    case .none: state = .empty
    case .unreadable:
        FileHandle.standardError.write(Data("aism: state file is unreadable\n".utf8))
        state = .empty
    case .corrupt:
        FileHandle.standardError.write(
            Data("aism: state file is corrupt; start the app to recover it\n".utf8))
        state = .empty
    case .newerSchema(let version):
        FileHandle.standardError.write(
            Data("aism: state schema \(version) is newer than this app\n".utf8))
        state = .empty
    }
    if !ServerHost.isSocketAlive(path: socketPath) {
        state = Reducer.markingAllLiveStale(state, at: reference)
    }
    return state
}

/// German, content-free operator hints for common misconfiguration.
func trackingStatusHint(provider: String, state: ProviderConfigurationState) -> String? {
    switch (provider, state) {
    case ("grok", .missing):
        return "Hooks unter ~/.grok/hooks fehlen"
    default:
        return nil
    }
}

/// Merge catalog channels, installer status and local-source scan into provider rows.
/// Pure enough for structural checks; I/O lives in the callers that supply scans.
func providerTrackingRows(
    catalog: [ProviderDescriptor] = AIProviderCatalog.all,
    integrations: [ProviderIntegrationResult],
    sourceScans: [(providerID: String, verification: SourceVerification, result: ScanResult)],
    clientDetected: (String) -> Bool = { ProviderVersionDetector.isClientDetected(provider: $0) }
) -> [[String: Any]] {
    let integrationByID = Dictionary(uniqueKeysWithValues: integrations.map { ($0.provider, $0) })
    let scanByID = Dictionary(uniqueKeysWithValues: sourceScans.map { ($0.providerID, $0) })
    return catalog.map { descriptor in
        let integration = integrationByID[descriptor.id]
        let state: ProviderConfigurationState
        let reason: ProviderConfigurationReason
        if let integration {
            state = integration.state
            reason = integration.reason
        } else if descriptor.channels.autoInstaller {
            state = .missing
            reason = .none
        } else {
            state = .notDetected
            reason = .none
        }
        let scan = scanByID[descriptor.id]
        var row: [String: Any] = [
            "provider": descriptor.id,
            "state": state.rawValue,
            "reason": reason.rawValue,
            // Presence detection runs for every catalog entry: an emit-only
            // adapter row that says "not detected" while the client is
            // installed would read as "nothing to see here".
            "clientDetected": clientDetected(descriptor.id),
            "channels": [
                "autoInstaller": descriptor.channels.autoInstaller,
                "localSource": descriptor.channels.localSource.rawValue,
                "defaultRelayNeedsProviderFlag":
                    descriptor.channels.defaultRelayNeedsProviderFlag,
            ] as [String: Any],
            "channelHealth": integration?.channels.map { channel in
                [
                    "channel": channel.channel.rawValue,
                    "state": channel.state.rawValue,
                    "reason": channel.reason.rawValue,
                    "lastObservedAt": channel.lastObservedAt.map {
                        ISO8601DateFormatter().string(from: $0) as Any
                    } ?? NSNull(),
                    "evidenceCount": channel.evidenceCount,
                ] as [String: Any]
            } ?? [],
            "localSource": [
                "verification": scan?.verification.rawValue ?? "unavailable",
                "rosterReadable": scan?.result.rosterReadable ?? false,
                "sessionCount": scan?.result.sessions.count ?? 0,
                "deferredBySource": scan?.result.deferredSessions.count ?? 0,
                "subagentsExcluded": scan?.result.diagnostics.subagentsExcluded ?? 0,
                "headersUnclassified": scan?.result.diagnostics.headersUnclassified ?? 0,
                "backgroundShellHolders": scan?.result.diagnostics.backgroundShellHolders ?? 0,
            ] as [String: Any],
        ]
        if let hint = trackingStatusHint(provider: descriptor.id, state: state) {
            row["hint"] = hint
        }
        return row
    }
}

func applyingChannelEvidence(
    _ integrations: [ProviderIntegrationResult],
    state: MonitorState
) -> [ProviderIntegrationResult] {
    struct Evidence {
        var count = 0
        var lastObservedAt = Date.distantPast
    }
    func channel(for kind: SensorKind) -> ProviderIntegrationChannel? {
        switch kind {
        case .runtimeAPI: return .controlledRuntime
        case .nativeHook: return .hooks
        case .openTelemetry: return .otel
        case .localArtifact: return .localRecovery
        case .process: return .processLiveness
        case .window, .userInterface, .system, .unknown: return nil
        }
    }
    var evidence: [String: [ProviderIntegrationChannel: Evidence]] = [:]
    func add(provider: String, sensor: SensorID, observedAt: Date) {
        guard let channel = channel(for: sensor.kind) else { return }
        var value = evidence[provider]?[channel] ?? Evidence()
        value.count += 1
        value.lastObservedAt = max(value.lastObservedAt, observedAt)
        evidence[provider, default: [:]][channel] = value
    }
    for record in state.sessions.values {
        let provider = record.identity.key.provider
        for value in record.evidence.statusLedger.values {
            add(provider: provider, sensor: value.sensor, observedAt: value.observedAt)
        }
        for value in record.evidence.livenessLedger.values {
            add(provider: provider, sensor: value.sensor, observedAt: value.observedAt)
        }
    }
    return integrations.map { input in
        var result = input
        result.channels = input.channels.map { health in
            guard let found = evidence[input.provider]?[health.channel],
                found.count > 0
            else { return health }
            return ProviderChannelHealth(
                channel: health.channel,
                state: .observed,
                lastObservedAt: found.lastObservedAt,
                evidenceCount: found.count)
        }
        return result
    }
}

func trackingStatusObject(reference: Date = Date()) -> [String: Any] {
    let state = loadDisplayState(reference: reference)
    // One clock for projection and presentation: the hide windows are read
    // from `now`, so a reference other than wall time must reach both.
    let sessions = SessionSort.visibleSorted(
        state.effectiveSessions(now: reference), now: reference
    ).map {
        session -> [String: Any] in
        let conflicts = session.fusionDecision.conflicts.map {
            [
                "left": $0.left.storageKey,
                "right": $0.right.storageKey,
                "reason": $0.reason.rawValue,
            ]
        }
        var value: [String: Any] = [
            "provider": session.key.provider,
            "sessionID": session.key.providerSessionID,
            "activity": label(for: session.activity),
            "attention": session.attention.rawValue,
            "confidence": session.confidence.rawValue,
            "lifecycle": session.lifecycle.rawValue,
            "fusion": [
                "reason": session.fusionDecision.reason.rawValue,
                "score": session.fusionDecision.score,
                "supportingSensors":
                    session.fusionDecision.supportingSensors.map(\.storageKey),
                "conflicts": conflicts,
                "ageSeconds": session.fusionDecision.age ?? NSNull(),
            ] as [String: Any],
        ]
        if let version = state.sessions[session.key.storageKey]?
            .evidence.metadata.providerVersion
        {
            value["providerVersion"] = version
        }
        return value
    }
    let integrations = applyingChannelEvidence(
        ProviderIntegrationManager.status(
            paths: providerPaths(),
            relayInvocation: relayInvocationForCurrentBinary(syncingStableCopy: false),
            otlp: currentOTLPInstallConfiguration()), state: state)
    let now = reference
    let sourceScans = LocalSourceRegistry.default(home: providerHomeURL).map { source in
        (providerID: source.providerID, verification: source.verification, result: source.scan(now: now))
    }
    let providers = providerTrackingRows(
        integrations: integrations,
        sourceScans: sourceScans)
    let ended = Set(
        state.sessions.compactMap { key, record -> String? in
            if case .ended = record.evidence.liveness.assessment { return key }
            return nil
        })
    let preview = LocalSourceScanner.diff(
        previous: .empty, results: sourceScans.map { ($0.providerID, $0.result) },
        knownKeys: Set(state.sessions.keys), endedKeys: ended, now: reference)
    let pipeline = SessionDisplayProjectionPipeline()
    return [
        "shadowVisibility": pipeline.visibilityCounts(for: state, mode: .shadow, now: reference),
        "fusionVisibility": pipeline.visibilityCounts(for: state, mode: .fusion, now: reference),
        "scanPreviewBasis": "emptyLedger",
        "scanPreview": [
            "selected": preview.diagnostics.observedSessions,
            "deferred": preview.diagnostics.cappedSessions,
        ],
        "schemaVersion": MonitorState.currentSchemaVersion,
        "receiver": [
            "listening": ServerHost.isSocketAlive(path: socketPath),
            "transport": "unix",
        ],
        "providers": providers,
        "sessions": sessions,
    ]
}

func writeJSON(_ object: Any, to handle: FileHandle = .standardOutput) {
    guard
        let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    else {
        fail("cannot encode diagnostic JSON")
    }
    handle.write(data + Data([0x0A]))
}

func executablePath(named name: String) -> String? {
    ProviderVersionDetector.executablePath(named: name)
}

func versionString(for provider: String) -> String? {
    ProviderVersionDetector.detect(provider: provider)
}

switch arguments.first ?? "app" {
case "statusline":
    let shouldCapture = { RelaySelfTestProbe.isListening(socketPath: socketPath) }
    if AntigravityStatusLineBridge.handlesProvider(flagValue("--provider", in: arguments)) {
        exit(AntigravityStatusLineBridge.run(arguments: arguments, home: providerHomeURL, shouldCapture: shouldCapture))
    }
    exit(ClaudeStatusLineBridge.run(arguments: arguments, home: providerHomeURL, shouldCapture: shouldCapture))

case "relay":
    let status = Relay.runHook(
        socketPath: socketPath,
        explicitProvider: flagValue("--provider", in: arguments),
        declaredHookEvent: flagValue("--hook-event", in: arguments))
    if arguments.contains("--codex-hook-response") {
        HookStdio.write("{}\n")
    }
    exit(status)

case "emit":
    guard let providerInput = flagValue("--provider", in: arguments),
        let provider = AIProviderCatalog.canonicalID(providerInput)
    else {
        fail("emit requires a supported --provider")
    }
    guard let sessionID = flagValue("--session", in: arguments), !sessionID.isEmpty else {
        fail("emit requires --session")
    }
    guard let event = flagValue("--event", in: arguments) else {
        fail("emit requires --event")
    }
    let mapped: (name: String, notification: String?)
    switch event {
    case "start": mapped = ("SessionStart", nil)
    case "working": mapped = ("UserPromptSubmit", nil)
    case "permission": mapped = ("PermissionRequest", nil)
    case "permission-resolved": mapped = ("PermissionResult", nil)
    case "needs-input": mapped = ("Notification", NotificationKind.agentNeedsInput.rawValue)
    case "finished": mapped = ("Stop", nil)
    case "interrupt": mapped = ("Interrupt", nil)
    case "error": mapped = ("StopFailure", nil)
    case "cwd-changed": mapped = ("CwdChanged", nil)
    case "ended": mapped = ("SessionEnd", nil)
    default: fail("unsupported emit event '\(event)'")
    }
    var object: [String: Any] = [
        "hook_event_name": mapped.name,
        "session_id": sessionID,
    ]
    if let notification = mapped.notification { object["notification_type"] = notification }
    if let cwd = flagValue("--cwd", in: arguments) { object["cwd"] = cwd }
    if let root = flagValue("--workspace-root", in: arguments) { object["workspace_root"] = root }
    if let model = flagValue("--model", in: arguments) {
        // A structured model token, not free text. The receiver normalizes it
        // fail-closed and only carries it for providers with a verified
        // producer contract; for everyone else it is dropped at the boundary.
        guard !model.isEmpty else { fail("--model must not be empty") }
        object[provider == "antigravity" ? "modelName" : "model"] = model
    }
    guard let data = try? JSONSerialization.data(withJSONObject: object) else {
        fail("cannot encode emit event")
    }
    exit(Relay.runExplicit(input: data, socketPath: socketPath, provider: provider))

case "self-test":
    let nonce = UUID().uuidString
    switch HealthProbeClient.run(socketPath: socketPath, nonce: nonce, timeout: 1) {
    case .success(let response):
        let object: [String: Any] = ["ok": true, "nonce": response.nonce]
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    case .failure(let reason):
        let object: [String: Any] = ["ok": false, "reason": reason.rawValue]
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        FileHandle.standardError.write(data + Data([0x0A]))
        exit(1)
    }

case "doctor":
    // Read-only by construction: the stable relay copy is reported, never
    // synced; no state, settings, hook or preference value is written; the
    // only child process is this installation's own relay `self-test`, which
    // talks to the local Unix socket. Output carries typed reasons only.
    let doctorRelay = relayInvocationForCurrentBinary(syncingStableCopy: false)
    let doctorStatuses = ProviderIntegrationManager.status(
        paths: providerPaths(),
        relayInvocation: doctorRelay,
        otlp: currentOTLPInstallConfiguration())
    let report = DoctorReport.build(
        inputs: DoctorInputs(
            providerStatus: { doctorStatuses },
            relayPath: {
                RelayPathCheck.live(
                    installedRelayCommands: HookInstaller.installedRelayCommands(
                        settingsURL: settingsURL),
                    expected: doctorRelay.displayCommand)
            },
            stableCopyUsable: { stableRelay.isUsable },
            relaySelfTest: {
                OnboardingSelfTestService.runRelayExecutableBlocking(
                    doctorRelay.executable, socketPath: socketPath, timeout: 1.7)
            },
            stateInspection: { FileStateStore(fileURL: stateURL).inspect() },
            socket: { DoctorFileFacts.inspect(path: socketPath) },
            spoolDirectory: {
                DoctorFileFacts.inspect(
                    path: URL(fileURLWithPath: socketPath).deletingLastPathComponent().path)
            },
            spoolFile: {
                DoctorFileFacts.inspect(path: EventSpool.Config.besideSocket(socketPath).url.path)
            },
            preferencesDomainAvailable: { resolvedPreferences.recordingDomainAvailable },
            preferencesEvidence: { resolvedPreferences.store.providerSetupOptOutEvidencePerDomain },
            clientDetected: {
                ProviderVersionDetector.isClientDetected(provider: $0, home: providerHomeURL)
            },
            providerSetupOptedOut: {
                resolvedPreferences.store.providerSetupOptOutEvidence == .recorded(true)
            },
            integrationConsentPending: {
                resolvedPreferences.recordingDomainAvailable
                    && resolvedPreferences.store.integrationConsentPending
            }))
    if arguments.contains("--json") {
        FileHandle.standardOutput.write(report.jsonData() + Data([0x0A]))
    } else {
        for line in report.textLines() { print(line) }
    }
    exit(report.ok ? 0 : 1)

case "state-compatibility":
    let supported = MonitorState.currentSchemaVersion
    switch FileStateStore(fileURL: stateURL).inspect() {
    case .none:
        writeJSON(["compatible": true, "supportedSchema": supported, "state": "missing"])
    case .ok(_), .repaired(_, _, _, _):
        writeJSON(["compatible": true, "supportedSchema": supported, "state": "readable"])
    case .newerSchema(let version):
        FileHandle.standardError.write(
            Data(
                "aism: state schema \(version) is newer than supported schema \(supported)\n".utf8))
        exit(3)
    case .unreadable:
        FileHandle.standardError.write(
            Data(
                "aism: state compatibility cannot be proven: file is unreadable\n".utf8))
        exit(4)
    case .corrupt:
        FileHandle.standardError.write(
            Data(
                "aism: state compatibility cannot be proven: file is corrupt\n".utf8))
        exit(4)
    }

case "tracking":
    switch arguments.dropFirst().first {
    case "status":
        let object = trackingStatusObject()
        if arguments.contains("--json") {
            writeJSON(object)
        } else {
            let providers = object["providers"] as? [[String: Any]] ?? []
            for provider in providers {
                let local = provider["localSource"] as? [String: Any]
                let verification = local?["verification"] as? String ?? "unavailable"
                let sessions = local?["sessionCount"] as? Int ?? 0
                var cells = [
                    provider["provider"] as? String ?? "unknown",
                    provider["state"] as? String ?? "unknown",
                    provider["reason"] as? String ?? "none",
                    verification,
                    "\(sessions)",
                ]
                if let hint = provider["hint"] as? String, !hint.isEmpty {
                    cells.append(hint)
                }
                print(cells.joined(separator: "\t"))
            }
            let sessions = object["sessions"] as? [[String: Any]] ?? []
            print("\(sessions.count) session(s)")
        }

    case "self-test":
        guard let rawProvider = flagValue("--provider", in: arguments),
            let provider = AIProviderCatalog.canonicalID(rawProvider),
            ProviderIntegrationManager.supportedProviders.contains(provider)
        else {
            fail(
                "tracking self-test requires --provider "
                    + ProviderIntegrationManager.supportedProviders.joined(separator: "|"))
        }
        let integration =
            ProviderIntegrationManager.status(
                paths: providerPaths(),
                relayInvocation: relayInvocationForCurrentBinary(syncingStableCopy: false),
                otlp: currentOTLPInstallConfiguration()
            )
            .first { $0.provider == provider }
            ?? ProviderIntegrationResult(provider: provider, state: .missing)
        let source = LocalSourceRegistry.default(home: providerHomeURL)
            .first { $0.providerID == provider }
        let sourceVerification = source?.verification.rawValue ?? "unavailable"
        let version = versionString(for: provider)
        let probe = HealthProbeClient.run(
            socketPath: socketPath, nonce: UUID().uuidString, timeout: 1)
        let receiverOK: Bool
        let receiverReason: String
        switch probe {
        case .success:
            receiverOK = true
            receiverReason = "none"
        case .failure(let reason):
            receiverOK = false
            receiverReason = reason.rawValue
        }
        let configured =
            integration.state == .configured
            || integration.state == .unchanged
        // Recovery is only claimed for a source that actually reads local
        // files. Client-events-only providers deliver evidence through the
        // relay and must not present file recovery as a capability.
        let recoveryAvailable =
            source != nil
            && (source?.verification == .verifiedOnReferenceMachine
                || source?.verification == .pathsVerifiedOnly)
        let ok = receiverOK && version != nil && (configured || recoveryAvailable)
        writeJSON([
            "ok": ok,
            "provider": provider,
            "version": version.map { $0 as Any } ?? NSNull(),
            "receiver": receiverOK ? "healthy" : "unavailable",
            "receiverReason": receiverReason,
            "configuration": integration.state.rawValue,
            "configurationReason": integration.reason.rawValue,
            "recoverySensor": sourceVerification,
            "capabilities": [
                "activity", "liveness",
                configured ? "native-events" : "recovery-only",
            ],
        ])
        exit(ok ? 0 : 1)

    case "shadow":
        // Turns the "seven conflict-free shadow days" release criterion into a
        // number that can be read instead of asserted.
        let shadowProvider: String?
        if let requested = flagValue("--provider", in: arguments) {
            guard let canonical = AIProviderCatalog.canonicalID(requested),
                canonical == "codex"
            else {
                fail("tracking shadow currently supports --provider codex")
            }
            shadowProvider = canonical
        } else {
            shadowProvider = nil
        }
        let log = ShadowComparisonLog(
            url: stateURL.deletingLastPathComponent()
                .appendingPathComponent(
                    shadowProvider.map { "fusion-shadow-\($0).json" }
                        ?? "fusion-shadow.json"))
        let summary = log.summary()
        if arguments.contains("--json") {
            writeJSON([
                "ok": summary.meetsRequirement,
                "provider": shadowProvider.map { $0 as Any } ?? NSNull(),
                "records": summary.records,
                "conflictFreeDays": summary.conflictFreeDays,
                "requiredConflictFreeDays": ShadowRolloutSummary.requiredConflictFreeDays,
                "lastDifferenceAt": summary.lastDifferenceAt
                    .map { ISO8601DateFormatter().string(from: $0) as Any } ?? NSNull(),
                "activityDifferences": summary.activityDifferences,
                "lifecycleDifferences": summary.lifecycleDifferences,
                "conflictDifferences": summary.conflictDifferences,
                "confidenceDifferences": summary.confidenceDifferences,
                "trustDifferences": summary.confidenceDifferences,
            ])
        } else {
            print("records\t\(summary.records)")
            print(
                "conflict-free days\t\(summary.conflictFreeDays)/"
                    + "\(ShadowRolloutSummary.requiredConflictFreeDays)")
            print(
                "activity/lifecycle/conflict\t\(summary.activityDifferences)/"
                    + "\(summary.lifecycleDifferences)/\(summary.conflictDifferences)")
            print("confidence (informativ)\t\(summary.confidenceDifferences)")
            print(
                summary.meetsRequirement
                    ? "verdict\tfusion rollout criterion met"
                    : "verdict\tnot yet met")
        }
        exit(summary.meetsRequirement ? 0 : 1)

    case "hosts":
        // What the window-jump layer sees right now. Content-free: bundle
        // identifiers and capability names only, never a window title.
        let adapters = HostAdapters.makeAll()
        let rows = adapters.map { adapter -> [String: Any] in
            let descriptor = adapter.descriptor
            var windows = 0
            var enumerationError: Any = NSNull()
            switch adapter.enumerateWindows(budget: AXBudget()) {
            case .success(let facts):
                windows = facts.count
            case .failure(let failure):
                // Name the cause. A bare -1 could not tell "no permission for
                // this process" apart from "the host is slow".
                switch failure {
                case .notTrusted: enumerationError = "notTrusted"
                case .timedOut: enumerationError = "timedOut"
                case .noValue: enumerationError = "noValue"
                case .appGone: enumerationError = "appGone"
                case .apiError(let code): enumerationError = "apiError(\(code))"
                case .ambiguousWindow: enumerationError = "ambiguousWindow"
                case .staleBinding: enumerationError = "staleBinding"
                case .menuUnreadable: enumerationError = "menuUnreadable"
                }
            }
            return [
                "host": descriptor.hostID,
                "displayName": descriptor.displayName,
                "bundleID": descriptor.bundleID,
                "family": descriptor.family.rawValue,
                "version": descriptor.detectedVersion.map { $0 as Any } ?? NSNull(),
                "verified": descriptor.isRealMatrixVerified,
                "resolvable": adapter.capabilities
                    .contains(CapabilityDetection.requiredForResolution),
                "degraded": CapabilityDetection.degradedFeatures(for: descriptor),
                "windows": windows,
                "enumerationError": enumerationError,
            ]
        }
        if arguments.contains("--json") {
            writeJSON([
                "accessibilityTrusted": AXTrust.isTrusted(),
                "hosts": rows,
            ])
        } else {
            print("accessibility\t\(AXTrust.isTrusted() ? "granted" : "denied")")
            for row in rows {
                print(
                    [
                        row["host"] as? String ?? "?",
                        row["version"] as? String ?? "-",
                        (row["resolvable"] as? Bool ?? false) ? "resolvable" : "skipped",
                        "\(row["windows"] as? Int ?? 0) window(s)",
                        row["enumerationError"] as? String ?? "ok",
                    ].joined(separator: "\t"))
            }
        }

    case "nav-capture":
        // Turns the windows that are open right now into a lab fixture. Only
        // what `WindowCandidateBuilder` already normalised leaves this command:
        // no window title, no AX element, no session identifier.
        let now = Date()
        var windows: [[String: Any]] = []
        for adapter in HostAdapters.makeAll() {
            guard case .success(let facts) = adapter.enumerateWindows(budget: AXBudget()) else {
                continue
            }
            for fact in facts {
                let candidate = WindowCandidateBuilder.build(
                    fact, host: adapter.descriptor, now: now)
                var row: [String: Any] = [
                    "id": candidate.candidate.fingerprint.windowToken.rawValue,
                    "hostBundleID": candidate.candidate.hostBundleID,
                    "pid": fact.pid,
                    "isFocused": candidate.candidate.hasFreshFocus,
                    "truth": false,
                ]
                if let start = fact.processStartTimeMicros {
                    row["processStartTimeMicros"] = start
                }
                if let root = candidate.candidate.workspaceRoot { row["workspaceRoot"] = root }
                if let name = candidate.candidate.projectName { row["projectName"] = name }
                windows.append(row)
            }
        }
        let fixture: [String: Any] = [
            "note": "Mark one window with \"truth\": true and add a session, "
                + "then paste this into a scenario.",
            "windows": windows,
        ]
        if let path = flagValue("--out", in: arguments) {
            guard
                let data = try? JSONSerialization.data(
                    withJSONObject: fixture, options: [.prettyPrinted, .sortedKeys])
            else {
                fail("cannot encode the capture")
            }
            do {
                try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch {
                fail("cannot write \(path): \(error)")
            }
            print("captured \(windows.count) window(s) to \(path)")
        } else {
            writeJSON(fixture)
        }

    case "resolve":
        // Answers the one question a failed click leaves behind: WHY. It runs
        // the same adapters, the same builder and the same scorer the app runs,
        // and prints the verdict per session plus the channels that would be
        // tried for it.
        let now = Date()
        let state = loadDisplayState(reference: now)
        var built: [BuiltCandidate] = []
        for adapter in HostAdapters.makeAll() {
            guard adapter.capabilities.contains(CapabilityDetection.requiredForResolution),
                case .success(let facts) = adapter.enumerateWindows(budget: AXBudget())
            else {
                continue
            }
            built.append(
                contentsOf: facts.map {
                    WindowCandidateBuilder.build($0, host: adapter.descriptor, now: now)
                })
        }
        var rows: [[String: Any]] = []
        for record in state.sessions.values {
            if case .ended = record.evidence.liveness.assessment { continue }
            let meta = record.evidence.metadata
            let enriched = WindowCandidateBuilder.enrich(
                built,
                sessionProcess: record.identity.process,
                sessionProcessTree: meta.processTree)
            var input = CorrelationInput(
                session: record.identity, cwd: meta.cwd, tty: meta.tty,
                candidates: enriched, now: now)
            input.expectedHostBundleIDs = HostCatalog.allBundleIDs
            input.workspaceRoot = meta.workspaceRoot
            input.hostWindowToken = meta.hostWindowToken
            if arguments.contains("--debug") {
                print(
                    "  DEBUG session pid=\(record.identity.process?.pid.description ?? "nil") "
                        + "tree=\(meta.processTree)")
                for (index, candidate) in enriched.enumerated() {
                    print(
                        "    cand[\(index)] ownerPID=\(built[index].ownerPID) "
                            + "ancestors=\(candidate.ancestorPIDs) name=\(candidate.projectName ?? "-") "
                            + "focus=\(candidate.hasFreshFocus)")
                }
            }
            let resolution = CorrelationScorer.resolve(input)
            var verdict = "unbound"
            var detail = ""
            switch resolution {
            case .unique(_, let score, let reasons):
                verdict = "unique"
                detail = "score \(score): \(reasons.map(\.rawValue).joined(separator: ","))"
            case .ambiguous(let ranked):
                verdict = "ambiguous"
                // The scores are the actionable part: they say which signal is
                // missing and how far the winner is from binding.
                detail = ranked.prefix(4).map {
                    "\($0.score)[\($0.reasons.map(\.rawValue).joined(separator: "+"))]"
                }.joined(separator: " ")
            case .unbound: verdict = "unbound"; detail = "kein Fenster passt"
            case .unavailable(let reason): verdict = "unavailable"; detail = reason.rawValue
            case .stale: verdict = "stale"
            }
            rows.append([
                "provider": record.identity.key.provider,
                "session": String(record.identity.key.providerSessionID.prefix(12)),
                "verdict": verdict,
                "detail": detail,
                "workspaceRoot": meta.workspaceRoot.map { $0 as Any } ?? NSNull(),
                "hostProgram": meta.hostProgram.map { $0 as Any } ?? NSNull(),
                "hostWindowToken": meta.hostWindowToken.map { $0 as Any } ?? NSNull(),
                "tty": meta.tty.map { $0 as Any } ?? NSNull(),
            ])
        }
        if arguments.contains("--json") {
            writeJSON(["candidates": built.count, "sessions": rows])
        } else {
            print("candidates\t\(built.count)")
            for row in rows {
                print(
                    [
                        row["session"] as? String ?? "?",
                        row["verdict"] as? String ?? "?",
                        row["detail"] as? String ?? "",
                        "ws=" + ((row["workspaceRoot"] as? String) ?? "-"),
                        "locator=" + ((row["hostWindowToken"] as? String) ?? "-"),
                    ].joined(separator: "\t"))
            }
        }

    default:
        fail("tracking requires 'status', 'self-test', 'shadow', 'hosts', 'nav-capture' or 'resolve'")
    }

case "launch":
    guard let rawProvider = flagValue("--provider", in: arguments),
        let provider = AIProviderCatalog.canonicalID(rawProvider),
        provider == "codex" || provider == "kimi-code"
    else {
        fail("launch requires --provider codex|kimi")
    }
    let cwd =
        flagValue("--cwd", in: arguments)
        .map(URL.init(fileURLWithPath:))
        ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory),
        isDirectory.boolValue
    else {
        fail("launch --cwd must be an existing directory")
    }
    let command = provider == "codex" ? "codex" : "kimi"
    guard let executable = executablePath(named: command) else {
        fail("\(command) executable not found in PATH")
    }
    // nosemgrep: aism-process-construction -- codex/kimi executable resolved from PATH by executablePath(named:) (main.swift:453, ProviderVersionDetector.executablePath), fixed argv, no shell
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments =
        provider == "codex"
        ? ["app-server", "--stdio"] : ["acp"]
    process.currentDirectoryURL = cwd.standardizedFileURL
    var environment = ProcessInfo.processInfo.environment
    environment["AISM_SOCKET_PATH"] = socketPath
    environment["AISM_PROVIDER"] = provider
    process.environment = environment
    let childInput = Pipe()
    let childOutput = Pipe()
    process.standardInput = childInput
    process.standardOutput = childOutput
    process.standardError = FileHandle.standardError
    let capture = RuntimeSessionCapture(provider: provider, socketPath: socketPath)
    func observe(_ data: Data, direction: RuntimeBridgeDirection) {
        for signal in capture.observe(data, direction: direction) {
            _ = RuntimeEventEmitter.emit(signal, socketPath: socketPath)
        }
    }
    FileHandle.standardInput.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty else {
            handle.readabilityHandler = nil
            childInput.fileHandleForWriting.closeFile()
            return
        }
        observe(data, direction: .clientToProvider)
        childInput.fileHandleForWriting.write(data)
    }
    childOutput.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty else {
            handle.readabilityHandler = nil
            return
        }
        observe(data, direction: .providerToClient)
        FileHandle.standardOutput.write(data)
    }
    do {
        try process.run()
        process.waitUntilExit()
        FileHandle.standardInput.readabilityHandler = nil
        childOutput.fileHandleForReading.readabilityHandler = nil
        let trailing = childOutput.fileHandleForReading.readDataToEndOfFile()
        if !trailing.isEmpty {
            observe(trailing, direction: .providerToClient)
            FileHandle.standardOutput.write(trailing)
        }
        exit(process.terminationStatus)
    } catch {
        FileHandle.standardInput.readabilityHandler = nil
        childOutput.fileHandleForReading.readabilityHandler = nil
        fail("cannot launch \(provider): \(error)")
    }

case "serve":
    do {
        // Local sources are on by default and read `--provider-home`.
        // `--no-local-sources` restricts the host to hook traffic for
        // hook-only acceptance runs and for users who want hooks only.
        let running = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            pumps: arguments.contains("--no-local-sources")
                ? .disabled : HostPumpConfiguration(),
            providerHome: providerHomeURL)
        // This process holds the state lock now, so a token file beside the
        // state belongs to an AISM that is gone (a crash). It goes before any
        // bind, so status commands never read a token no receiver holds,
        // whether the port is 0, the bind fails or no OTLP starts at all.
        OTLPCredentialStore.invalidate(at: otlpTokenURL)
        // The state lock is per `--state`, not per provider home: only the
        // default state of this environment owns the default provider home's
        // `[otel]` block. A run on a custom `--state` must not rip the running
        // app's live block and token out of the same `~/.codex/config.toml`.
        if stateURL.standardizedFileURL == environmentPaths.stateURL.standardizedFileURL {
            _ = ProviderIntegrationManager.withdrawCrashLeftCodexOTel(paths: providerPaths())
        }
        var otlpReceiver: OTLPHTTPReceiver?
        // Set once this process wrote the managed block, so the exit path
        // takes back only what this process put there.
        var wroteOTLPBlock = false
        /// Stops the receiver and takes back what pointed at it, as the app's
        /// `withdrawOTLP` does: on a signal and when the listener fails after
        /// it was ready. Runs on the main queue.
        func withdrawOTLP() {
            guard let receiver = otlpReceiver else { return }
            receiver.stop()
            otlpReceiver = nil
            if wroteOTLPBlock {
                ProviderIntegrationManager.removeCodexOTelBlock(paths: providerPaths())
            }
            OTLPCredentialStore.invalidate(at: otlpTokenURL)
        }
        if !arguments.contains("--no-local-sources") {
            @discardableResult
            func reconcileProviders(otlp: OTLPInstallConfiguration?) -> Bool {
                let mayWrite = ProviderSetupOptOutPolicy.mayReconcileUnattended(
                    settings: persistedSettingsStore())
                let targetsNamed = HeadlessReconcilePolicy.mayReconcile(
                    providerHomeGiven: flagValue("--provider-home", in: arguments) != nil,
                    explicitlyRequested: arguments.contains(HeadlessReconcilePolicy.explicitFlag))
                if !targetsNamed {
                    FileHandle.standardError.write(
                        Data(
                            "aism: provider setup skipped; pass --provider-home or --reconcile-providers\n".utf8))
                    return false
                } else if mayWrite {
                    _ = ProviderIntegrationManager.reconcile(
                        paths: providerPaths(),
                        relayInvocation: relayInvocationForCurrentBinary(),
                        otlp: otlp,
                        onlyDetected: true,
                        writeGuard: .shared)
                    return true
                } else {
                    FileHandle.standardError.write(
                        Data(
                            "aism: automatic provider setup skipped (opt-out, first-run setup pending, or preferences unreadable)\n".utf8))
                    return false
                }
            }
            if otlpPort == 0 {
                FileHandle.standardError.write(
                    Data("aism: OTLP disabled (--otlp-port 0)\n".utf8))
                reconcileProviders(otlp: nil)
            } else {
                do {
                    // A fresh token per bind, persisted only once the listener
                    // is ready, as the app does.
                    let token = OTLPCredentialStore.makeToken()
                    let store = running.store
                    let receiver = try OTLPHTTPReceiver(
                        port: otlpPort,
                        bearerToken: token,
                        sink: { events in
                            for event in events { await store.apply(event) }
                        },
                        onFailure: { reason in
                            FileHandle.standardError.write(
                                Data("aism: OTLP receiver lost: \(reason)\n".utf8))
                            DispatchQueue.main.async { withdrawOTLP() }
                        })
                    try receiver.start()
                    do {
                        try OTLPCredentialStore.persist(token, at: otlpTokenURL)
                    } catch {
                        receiver.stop()
                        throw error
                    }
                    otlpReceiver = receiver
                    wroteOTLPBlock = reconcileProviders(
                        otlp: OTLPInstallConfiguration(
                            endpoint: receiver.endpoint, bearerToken: token))
                } catch {
                    // An unverified port must never receive the bearer token
                    // through a provider configuration. The reconcile without
                    // a receiver takes a block left by a crash out, as
                    // `--otlp-port 0` does.
                    FileHandle.standardError.write(
                        Data("aism: OTLP receiver unavailable: \(error)\n".utf8))
                    reconcileProviders(otlp: nil)
                }
            }
        }
        print("aism: listening on \(socketPath)")
        fflush(stdout)
        // Logout/kill deliver SIGTERM; drain the queue and unlink the socket
        // through the shutdown barrier instead of dying mid-write.
        let signalSources = [SIGTERM, SIGINT].map { sig -> DispatchSourceSignal in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                withdrawOTLP()
                Task {
                    let result = await running.shutdownAsync()
                    if case .persistenceFailed(let revision, let issue) = result {
                        FileHandle.standardError.write(
                            Data(
                                "aism: unclean shutdown at revision \(revision): \(issue.rawValue)\n"
                                    .utf8))
                        exit(1)
                    }
                    exit(0)
                }
            }
            source.resume()
            return source
        }
        // Lifecycle reconciliation, maintenance, spool draining and the local
        // session sources all run inside RunningServer.pumps, so `serve` and
        // the app behave identically instead of maintaining two copies.
        withExtendedLifetime((running, signalSources, otlpReceiver)) { dispatchMain() }
    } catch ServerHostError.alreadyRunning {
        fail("a server is already running on \(socketPath)")
    } catch {
        fail("cannot start server: \(error)")
    }

case "status":
    // The long-running `serve`/app process keeps persisted live sessions
    // current. If no `serve` is reachable on the socket, the persisted
    // `live` state is unverified after a restart/crash, so downgrade it to
    // stale FOR DISPLAY only — a standalone status must never show a dead
    // session as confidently working. When serve is up the probe connects
    // and genuine live state is shown as-is.
    var state: MonitorState
    switch FileStateStore(fileURL: stateURL).inspect() {
    case .ok(let loaded): state = loaded
    case .repaired(let loaded, let dropped, let sanitized, let capped):
        FileHandle.standardError.write(
            Data(
                repairReport(dropped: dropped, sanitized: sanitized, capped: capped).utf8))
        state = loaded
    case .none: state = .empty
    case .unreadable:
        FileHandle.standardError.write(Data("aism: state file is unreadable\n".utf8))
        state = .empty
    case .corrupt:
        FileHandle.standardError.write(Data("aism: state file is corrupt; start the app to recover it\n".utf8))
        state = .empty
    case .newerSchema(let version):
        FileHandle.standardError.write(Data("aism: state schema \(version) is newer than this app\n".utf8))
        state = .empty
    }
    // A quarantine or repair backup is suspected data loss. Reporting an
    // empty list without saying so would let it pass as "nothing is running".
    // The filename itself says which (state.corrupt-* vs state.repaired-*).
    for name in StatusRecovery.quarantineNamesToReport(stateURL: stateURL, now: Date()) {
        FileHandle.standardError.write(Data("aism: recovery: \(name)\n".utf8))
    }
    let reference = Date()
    if !ServerHost.isSocketAlive(path: socketPath) {
        state = Reducer.markingAllLiveStale(state, at: reference)
    }
    let sessions = SessionSort.visibleSorted(
        state.effectiveSessions(now: reference), now: reference)
    if sessions.isEmpty {
        print("no sessions")
    } else {
        for session in sessions {
            let minutes = max(0, Int(reference.timeIntervalSince(session.activityChangedAt) / 60))
            // Column 1 is the DERIVED presentation symbol (🟣 once a finish has
            // aged past finishedInactiveAfter); every column after it is the
            // RAW persisted record, which is why an inactive session still
            // prints `turnFinished` here. Do not "align" them: the store really
            // does hold turnFinished, and the age is printed in the last
            // column. Losing that distinction would make this dump useless for
            // telling a stored state from a projected one.
            print(
                [
                    StatusSymbol.symbol(for: session, now: reference),
                    session.projectName,
                    label(for: session.activity),
                    session.attention.rawValue,
                    session.confidence.rawValue,
                    session.lifecycle.rawValue,
                    "\(minutes)m",
                ].joined(separator: "  "))
        }
    }

case "providers":
    // `--integrations` adds the installed-integration state as a ninth column.
    // It is the read-only `ProviderIntegrationManager.status` probe the
    // clean-room check asserts against: it compares installed content and
    // writes nothing.
    let showsIntegrations = arguments.contains("--integrations")
    let integrations: [ProviderIntegrationResult] =
        showsIntegrations
        ? ProviderIntegrationManager.status(
            paths: providerPaths(),
            relayInvocation: relayInvocationForCurrentBinary(syncingStableCopy: false),
            otlp: currentOTLPInstallConfiguration())
        : []
    for provider in AIProviderCatalog.all {
        let installer = provider.channels.autoInstaller ? "yes" : "no"
        let source = provider.channels.localSource.rawValue
        let relayFlag = provider.channels.defaultRelayNeedsProviderFlag ? "yes" : "no"
        let detected = ProviderVersionDetector.isClientDetected(provider: provider.id) ? "yes" : "no"
        var columns = [
            provider.id,
            provider.displayName,
            provider.vendor,
            label(for: provider.coverage),
            installer,
            source,
            relayFlag,
            detected,
        ]
        if showsIntegrations {
            // Installer-backed providers must report their real status. A
            // catalog entry without an installer has no status to report, so it
            // reads `none`; `unknown` stays reserved for an installer-backed
            // provider that produced no status row at all.
            let state: String
            if provider.channels.autoInstaller {
                state =
                    integrations.first { $0.provider == provider.id }?.state.rawValue
                    ?? "unknown"
            } else {
                state = "none"
            }
            columns.append(state)
        }
        print(columns.joined(separator: "\t"))
    }

case "sources":
    // Read-only diagnostic: what the local session sources currently observe,
    // with no socket and no state involved. Prints structure only.
    let now = Date()
    for source in LocalSourceRegistry.default(home: providerHomeURL) {
        let result = source.scan(now: now)
        let header = "\(source.providerID)\t\(source.verification.rawValue)"
        guard result.rosterReadable else {
            print("\(header)\tnicht lesbar oder keine Pfade angenommen")
            continue
        }
        print(
            "\(header)\t\(result.sessions.count) Sessions"
                + "\t\(result.diagnostics.subagentsExcluded) Subagents ausgeschlossen"
                + "\t\(result.diagnostics.headersUnclassified) Header unklassifiziert"
                + "\t\(result.diagnostics.backgroundShellHolders) Shell-Hintergrund")
        for observed in result.sessions.sorted(by: {
            $0.key.providerSessionID < $1.key.providerSessionID
        }) {
            let age =
                observed.transcriptAdvancedAt
                .map { String(format: "%.0fs", now.timeIntervalSince($0)) } ?? "-"
            let bgShellAge =
                observed.backgroundShellObservedAt
                .map { String(format: "%.0fs", now.timeIntervalSince($0)) } ?? "-"
            print(
                [
                    "", observed.key.providerSessionID,
                    observed.pid.map(String.init) ?? "-",
                    observed.phase.rawValue, observed.basis.rawValue,
                    age, observed.cwd ?? "-",
                    "bg-shell \(bgShellAge)",
                ].joined(separator: "\t"))
        }
    }

case "install-hooks":
    refuseUnsandboxedPreferenceWrite(command: "install-hooks")
    guard UnixSocketPath.fits(socketPath) else {
        fail("socket path exceeds the unix domain socket limit (104 bytes): \(socketPath)")
    }
    let relayInvocation: RelayInvocation
    if let override = flagValue("--relay-command", in: arguments)
        .flatMap(RelayInvocation.parsingLegacyCommand)
    {
        relayInvocation = RelayInvocation(
            executable: override.executable,
            arguments: override.arguments + ["--socket", socketPath])
    } else {
        relayInvocation = relayInvocationForCurrentBinary()
    }
    guard let settingsStore = persistedSettingsStore() else {
        fail(unreadablePreferencesMessage(domain: decisionPreferenceDomainName))
    }
    do {
        try settingsStore.validateProviderSetupOptOutRevocation()
        try HookInstaller.validate(settingsURL: settingsURL)
        let bridge = StatusLineInstaller.bridgeExecutable(for: relayInvocation)
        try StatusLineInstaller.validate(settingsURL: settingsURL, executable: bridge)
        let outcome = try HookInstaller.install(
            settingsURL: settingsURL, relayInvocation: relayInvocation)
        let statusLine = try StatusLineInstaller.install(
            settingsURL: settingsURL, executable: bridge)
        let rewrittenLegacy = try settingsStore.revokeProviderSetupOptOut()
        settingsStore.providerSetupReofferDeclined = false
        reportPreferenceWrite(legacyIndices: rewrittenLegacy)
        AutomaticWriteGuard.shared.resumeAfterInstall()
        print(outcome.changed ? "hooks installed" : "hooks already installed")
        print(statusLine.changed ? "status line installed" : "status line already installed")
        if let backupURL = outcome.backupURL ?? statusLine.backupURL {
            print("backup: \(backupURL.path)")
        }
    } catch {
        fail("install failed: \(error)")
    }

case "uninstall-hooks":
    refuseUnsandboxedPreferenceWrite(command: "uninstall-hooks")
    guard UnixSocketPath.fits(socketPath) else {
        fail("socket path exceeds the unix domain socket limit (104 bytes): \(socketPath)")
    }
    let relayInvocation: RelayInvocation
    if let override = flagValue("--relay-command", in: arguments)
        .flatMap(RelayInvocation.parsingLegacyCommand)
    {
        relayInvocation = RelayInvocation(
            executable: override.executable,
            arguments: override.arguments + ["--socket", socketPath])
    } else {
        relayInvocation = relayInvocationForCurrentBinary(syncingStableCopy: false)
    }
    // Record the decision before removing, the same order SettingsModel uses.
    // Removing first would leave a window in which a running app's tick writes
    // the hooks back, and the opt-out set afterwards would then pin the
    // restored state instead of the removal.
    //
    // Same defaults domain the app reads, not a hardcoded .standard: with
    // --preferences-suite set, writing to .standard would record the opt-out
    // where nothing looks for it. The guard call below only affects this
    // process; across processes the persisted flag is what carries.
    guard let settingsStore = persistedSettingsStore() else {
        fail(unreadablePreferencesMessage(domain: decisionPreferenceDomainName))
    }
    do {
        try settingsStore.recordProviderSetupOptOut()
    } catch {
        fail("cannot record provider-setup opt-out: \(error.localizedDescription)")
    }
    settingsStore.providerSetupReofferDeclined = false
    reportPreferenceWrite()
    AutomaticWriteGuard.shared.suspendForUninstall()

    // Every provider, not only Claude: entries left behind would keep pointing
    // at a relay that is about to disappear.
    let uninstallResults = ProviderIntegrationManager.uninstallAll(
        paths: ProviderConfigurationPaths(
            root: providerHomeURL,
            claude: settingsURL),
        relayInvocation: relayInvocation)
    let removed = uninstallResults.filter { $0.state == .configured }
    print(
        removed.isEmpty
            ? "no hooks found"
            : "hooks removed: \(removed.map(\.provider).joined(separator: ", "))")
    // The full path, the same as install-hooks prints: a bare file name does
    // not tell the caller which provider directory to look in.
    for backup in uninstallResults.compactMap({ $0.backupURL?.path ?? $0.backupFileName }) {
        print("backup: \(backup)")
    }
    let blocked = uninstallResults.filter { $0.state == .blocked }
    if !blocked.isEmpty {
        // Exit non-zero: a partial removal that reports success would leave
        // entries behind while the caller believes they are gone.
        fail(
            "uninstall blocked: "
                + blocked.map { "\($0.provider) (\($0.reason.rawValue))" }
                .joined(separator: ", "))
    }

case "app":
    let liveRelayInvocation: @Sendable () -> RelayInvocation = {
        relayInvocationForCurrentBinary()
    }
    let appConfig = AppConfig(
        socketPath: socketPath, stateURL: stateURL, settingsURL: settingsURL,
        relayInvocationSource: liveRelayInvocation,
        paths: environmentPaths,
        preferencesSuiteName: preferencesSuiteName,
        legacyPreferencesSuiteName: legacyPreferencesSuiteName,
        preferencesFileURL: preferencesFileURL,
        legacyPreferencesFileURL: legacyPreferencesFileURL,
        providerHomeURL: providerHomeURL,
        otlpPort: otlpPort)
    MainActor.assumeIsolated { AppRunner.runApp(config: appConfig) }

case "help", "--help", "-h":
    print(usageText)

default:
    FileHandle.standardError.write(Data("aism: unknown command '\(arguments.first ?? "")'\n".utf8))
    FileHandle.standardError.write(Data(usageText.utf8))
    exit(1)
}
