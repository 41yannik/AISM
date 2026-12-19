import AppKit
import Combine
import CoreGraphics
import Foundation
import ServerKit
import ServerHost
import InstallerKit
import AppCore
import AdapterCore
import AccessibilityKit
import UIModel
import Persistence
import OTLPKit
import DomainCore
import LifecycleKit
import AccountKit
import SessionSourceKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    static var retainKey: UInt8 = 0

    private let config: AppConfig
    private var running: RunningServer?
    private var model: AppModel?
    private var statusController: StatusItemController?
    private var signalSources: [DispatchSourceSignal] = []
    private var lifecycleObserver: LifecycleObserver?

    // Set by later tasks; kept here so the status-item closures can reach them.
    var panelController: PanelController?
    var hotkey: GlobalHotkey?
    private var diagnosticsController: DiagnosticsWindowController?
    private var settingsModel: SettingsModel?
    private var accountsModel: AccountsModel?
    private var settingsController: SettingsWindowController?
    private var updateCheckController: UpdateCheckController?
    private var usageButtonCancellable: AnyCancellable?
    private var onboardingController: OnboardingWindowController?
    private var settingsStore: SettingsStore?

    private var resolutionService: WindowResolutionService?
    private var navigationController: NavigationController?
    /// The app the offer currently on screen points at. Held as the live
    /// process, not as a name, so going back activates exactly that instance.
    ///
    private var navigationOrigin: NSRunningApplication?
    /// Latest click wins. Cancelling the previous task is backed up by the
    /// controller's attemptID guard, so stale tasks cannot publish UI or seen.
    private var navigationTask: Task<Void, Never>?
    /// The last explicit signal/remedy waiting for the asynchronous macOS AX
    /// grant. Replaced by newer intent and consumed exactly once on grant.
    private var pendingAccessibilityRetry: String?
    private var axObserverBridge: AXObserverBridge?
    private var axSettingsModel: AXSettingsModel?
    private var screenRecordingSettingsModel: ScreenRecordingSettingsModel?
    private var axPollTimer: Timer?
    private var reconcileTimer: Timer?
    private var projectionTimer: Timer?
    private var shadowTimer: Timer?
    private var providerVersionTimer: Timer?
    private var screenObservers: [NSObjectProtocol] = []
    private var integrationGuardian: IntegrationGuardian?
    private var integrationAuditLog: IntegrationAuditLog?
    private var shadowComparisonLog: ShadowComparisonLog?
    private var codexShadowComparisonLog: ShadowComparisonLog?
    private var navigationOutcomeLog: NavigationOutcomeLog?
    private var otlpReceiver: OTLPHTTPReceiver?
    private var otlpInstallConfiguration: OTLPInstallConfiguration?
    /// Why the receiver is absent, so diagnostics can tell "never started"
    /// apart from "started and silent".
    private var otlpStartupError: String?
    private var providerVersions: [String: String] = [:]
    private var versionCache = ProviderVersionCache()
    private var versionTask: Task<Void, Never>?
    private var forceVersionRefresh = false
    /// Last live command observed from the executable vnode. argv[0] does not
    /// change when Finder or a build workflow moves a running app bundle.
    private var observedRelayCommand: String

    /// Maps the Persistence record onto the UIModel mirror.
    static func repairNotice(_ record: IntegrationRepairRecord) -> RepairNotice {
        RepairNotice(
            at: record.at, repaired: record.repaired,
            reason: record.repaired
                ? nil
                : String(record.outcome.split(separator: ".").last ?? "unbekannt"),
            backupFileName: record.backupFileName)
    }

    static func shouldRunWindowResolution(
        sessionCount: Int,
        forceHostInventory: Bool
    ) -> Bool {
        forceHostInventory || sessionCount > 0
    }

    public init(config: AppConfig) {
        self.config = config
        self.observedRelayCommand = config.relayCommand
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let running: RunningServer
        do {
            running = try ServerHost.start(
                socketPath: config.socketPath,
                stateURL: config.stateURL,
                providerHome: config.providerHomeURL)
        } catch ServerHostError.alreadyRunning {
            FileHandle.standardError.write(Data("AISessionMonitor läuft bereits\n".utf8))
            presentStartupFailure(
                title: L10n.text(
                    "startup.already.title",
                    default: "AISessionMonitor läuft bereits"),
                detail: L10n.text(
                    "startup.already.detail",
                    default: "Die vorhandene Instanz bleibt aktiv. Es wurde kein zweiter State-Writer gestartet."))
            return
        } catch {
            FileHandle.standardError.write(Data("Serverstart fehlgeschlagen: \(error)\n".utf8))
            presentStartupFailure(
                title: L10n.text(
                    "startup.failed.title",
                    default: "AISessionMonitor konnte nicht gestartet werden"),
                detail: L10n.text(
                    "startup.failed.detail",
                    default:
                        "Socket oder lokaler State konnten nicht sicher geöffnet werden. Die App wurde beendet, ohne einen erfolgreichen Start vorzutäuschen."
                ))
            return
        }
        self.running = running
        // The server holds the state lock now, so a token file beside the
        // state belongs to an AISM that is gone (a crash). It goes before any
        // bind, so status commands never read a token no receiver holds,
        // whether the port is 0, the bind fails or automatic setup is off.
        OTLPCredentialStore.invalidate(at: otlpTokenURL)
        // Withdraw any crash-left Codex [otel] block unconditionally before
        // opt-out short-circuits, matching `aism serve`, only when this app
        // owns the environment's default state file.
        if config.stateURL.standardizedFileURL == config.paths.stateURL.standardizedFileURL {
            _ = ProviderIntegrationManager.withdrawCrashLeftCodexOTel(
                paths: ProviderConfigurationPaths(
                    root: config.providerHomeURL, claude: config.settingsURL))
        }
        if config.automaticProviderSetup, config.otlpPort == 0 {
            FileHandle.standardError.write(Data("OTLP disabled (--otlp-port 0)\n".utf8))
        } else if config.automaticProviderSetup {
            do {
                // A fresh token per bind, persisted only once the listener is
                // ready: a token file never names a port AISM did not hold.
                let token = OTLPCredentialStore.makeToken()
                let store = running.store
                let receiver = try OTLPHTTPReceiver(
                    port: config.otlpPort,
                    bearerToken: token,
                    sink: { events in
                        for event in events { await store.apply(event) }
                    },
                    onFailure: { [weak self] reason in
                        Task { @MainActor in self?.withdrawOTLP(lostBecause: reason) }
                    })
                try receiver.start()
                do {
                    try OTLPCredentialStore.persist(token, at: otlpTokenURL)
                } catch {
                    receiver.stop()
                    throw error
                }
                self.otlpReceiver = receiver
                self.otlpInstallConfiguration = OTLPInstallConfiguration(
                    endpoint: receiver.endpoint, bearerToken: token)
            } catch {
                // Deliberately leaves `otlpInstallConfiguration` nil: without
                // a verified receiver no provider may be pointed at this port,
                // otherwise the bearer token would reach whoever owns it.
                // The tick's reconcile without a receiver takes a block left
                // by a crash out.
                self.otlpStartupError = String(describing: error)
                FileHandle.standardError.write(
                    Data("OTLP-Empfänger konnte nicht gestartet werden: \(error)\n".utf8))
            }
        }
        // Read live, not captured at launch: a receiver lost later must stop
        // being written into provider configurations.
        let activeOTLPConfiguration: () -> OTLPInstallConfiguration? = { [weak self] in
            self?.otlpInstallConfiguration
        }
        self.lifecycleObserver = LifecycleObserver(server: running) { [weak self] in
            guard let model = self?.model else { return }
            self?.refreshProviderVersions(force: true)
            Task { await model.refreshHealth(trigger: "wake", force: true) }
        }

        let config = self.config
        // Unattended repair of settings.json. Bounded by IntegrationRepairPolicy
        // and recorded next to the state file so the write stays auditable.
        let auditLog = IntegrationAuditLog(
            url: config.stateURL.deletingLastPathComponent()
                .appendingPathComponent("integration-audit.json"))
        self.integrationAuditLog = auditLog
        let shadowLog = ShadowComparisonLog(
            url: config.stateURL.deletingLastPathComponent()
                .appendingPathComponent("fusion-shadow.json"))
        self.shadowComparisonLog = shadowLog
        let codexShadowLog = ShadowComparisonLog(
            url: config.stateURL.deletingLastPathComponent()
                .appendingPathComponent("fusion-shadow-codex.json"))
        self.codexShadowComparisonLog = codexShadowLog
        let navigationLog = NavigationOutcomeLog(
            url: config.stateURL.deletingLastPathComponent()
                .appendingPathComponent("navigation-outcomes.json"))
        self.navigationOutcomeLog = navigationLog
        // Capture the Sendable leaves, not AppConfig itself: the guardian's
        // hooks are @Sendable and AppConfig is not.
        let settingsURL = config.settingsURL
        let relayInvocationSource = config.relayInvocationSource
        let providerPaths = ProviderConfigurationPaths(
            root: config.providerHomeURL, claude: config.settingsURL)
        // Shared with the CLI in this same binary, so both processes address
        // one domain. The bundled app owns `PreferenceDomains.appBundle`, and
        // naming it as a suite from inside the bundle is exactly what
        // Foundation refuses — see `PreferenceDomainPolicy`.
        let resolvedSettings = SettingsStore.persisted(
            requestedSuite: config.preferencesSuiteName,
            legacySuite: config.legacyPreferencesSuiteName,
            requestedFile: config.preferencesFileURL,
            legacyFile: config.legacyPreferencesFileURL,
            ownBundleIdentifier: Bundle.main.bundleIdentifier,
            productDomain: config.paths.preferencesDomain,
            legacyDomain: config.paths.legacyPreferencesDomain,
            unbundledPreferencesFile: config.paths.unbundledPreferencesFile)
        let settingsStore = resolvedSettings.store
        self.settingsStore = settingsStore
        let productIdentity = ProductIdentity.from(bundle: .main, environment: config.environment)
        let guardian = IntegrationGuardian(
            hooks: IntegrationGuardian.Hooks(
                status: {
                    RelayPathCheck.live(
                        installedRelayCommands: HookInstaller.installedRelayCommands(
                            settingsURL: settingsURL),
                        expected: relayInvocationSource().displayCommand)
                },
                hookStatus: {
                    HookInstaller.status(
                        settingsURL: settingsURL,
                        relayInvocation: relayInvocationSource())
                },
                repair: {
                    try HookInstaller.repair(
                        settingsURL: settingsURL,
                        relayInvocation: relayInvocationSource())
                },
                appendAudit: { auditLog.append($0) },
                recentAudit: { auditLog.read() },
                // The guardian installs on a fresh Mac too, so it follows the same
                // gate as the provider reconcile: no write before the first-run
                // consent, none while an opt-out stands.
                mayRepair: { @MainActor in
                    // Main-actor isolated, like `evaluate` and every other reader
                    // of this store; the compiler enforces it.
                    ProviderSetupOptOutPolicy.mayReconcileUnattended(
                        optedOut: settingsStore.providerSetupOptedOut,
                        onboardingPending: settingsStore.integrationConsentPending)
                }))
        self.integrationGuardian = guardian
        let inputs = DiagnosticsInputs(
            socketPath: config.socketPath,
            listening: { [weak self] in self?.running != nil },
            serverDiagnostics: { [weak self] in self?.running?.server.diagnosticsSnapshot() ?? ServerDiagnostics() },
            accessibilityTrusted: { AXTrust.isTrusted() },
            hooksInstalled: {
                HookInstaller.isInstalled(
                    settingsURL: config.settingsURL,
                    relayInvocation: config.relayInvocation)
            },
            hotkeyStatus: { [weak self] in
                guard let self else { return .failed }
                return HotkeyDiagnosticsStatus.resolve(
                    disabled: self.settingsStore?.hotkeyDisabled == true,
                    isRegistered: self.hotkey?.isRegistered == true,
                    lastRegistrationResult: self.hotkey?.lastRegistrationResult ?? .unavailable)
            },
            providerIntegrations: { [weak self] in
                ProviderIntegrationManager.status(
                    paths: providerPaths, relayInvocation: relayInvocationSource(),
                    otlp: activeOTLPConfiguration()
                ).map { input in
                    var value = input
                    value.detectedVersion = self?.providerVersions[input.provider]
                    return value
                }
            },
            telemetryDiagnostics: { [weak self] in
                // A receiver that never started must not read like a healthy
                // one that simply saw no traffic: both would show all zeros.
                guard let value = self?.otlpReceiver?.diagnosticsSnapshot() else {
                    return TelemetryDiagnostics(
                        lastError: "Empfänger nicht gestartet: "
                            + (self?.otlpStartupError ?? "deaktiviert"))
                }
                return TelemetryDiagnostics(
                    acceptedRequests: value.acceptedRequests,
                    rejectedRequests: value.rejectedRequests,
                    parserErrors: value.parserErrors,
                    acceptedEvents: value.acceptedEvents,
                    droppedCapacity: value.droppedCapacity,
                    lastSuccessfulObservation: value.lastSuccessfulObservation,
                    lastError: value.lastError)
            },
            signingStatus: AppSigningInspector.inspect().displayValue,
            productIdentity: productIdentity)

        // A development or test instance never registers itself as a login
        // item: that slot belongs to the installed app. Settings shows the
        // toggle disabled instead.
        let loginItem: LoginItemControlling =
            config.paths.registersLoginItem
            ? SMAppServiceLoginItem()
            : UnsupportedLoginItem()
        let loginStartModel = LoginStartModel(control: loginItem)
        let healthInputs = HealthInputs(
            persistenceHealth: { [weak self] in
                guard let store = self?.running?.store else {
                    return .unavailable(issue: .unknown)
                }
                return await store.health
            },
            persistenceRecovery: { [weak self] in
                guard let store = self?.running?.store else { return nil }
                return await store.recovery
            },
            hookStatus: {
                HookInstaller.status(
                    settingsURL: config.settingsURL,
                    relayInvocation: config.relayInvocation)
            },
            integrationStatus: {
                RelayPathCheck.live(
                    installedRelayCommands: HookInstaller.installedRelayCommands(
                        settingsURL: config.settingsURL),
                    expected: config.relayCommand)
            },
            loginStartState: { loginItem.currentState() },
            repairIntegration: { trigger in
                // A standing opt-out outranks the configuration flag: the user
                // removed the hooks, so nothing unattended writes until the
                // launch offer has been answered.
                if config.automaticProviderSetup,
                    ProviderSetupOptOutPolicy.mayReconcileUnattended(
                        optedOut: settingsStore.providerSetupOptedOut,
                        onboardingPending: settingsStore.integrationConsentPending),
                    ["launch", "wake", "manual", "relayPathChange"].contains(trigger)
                {
                    // Only the unattended triggers pass the brake. "manual"
                    // arrives on the same path but is a person pressing repair,
                    // and the guard refuses *before* the run, independently of
                    // whether anything would change: routing it through would
                    // silently deny a user who clicks within five minutes of
                    // any changing reconcile.
                    let outcomes = ProviderIntegrationManager.reconcile(
                        paths: providerPaths,
                        relayInvocation: relayInvocationSource(),
                        otlp: activeOTLPConfiguration(),
                        onlyDetected: true,
                        writeGuard: trigger == "manual" ? nil : .shared)
                    // A refused run is not repair history. Without this filter
                    // one refusal writes six failed.* records into a 20-record
                    // ring and evicts what actually happened; the 60-second tick
                    // filters the same reason.
                    for outcome in outcomes
                    where outcome.state != .unchanged
                        && outcome.state != .notDetected
                        && outcome.reason != .automaticWriteBudgetExhausted
                    {
                        let result: String
                        switch outcome.state {
                        case .configured: result = "repaired"
                        case .blocked, .degraded:
                            result = "failed.\(outcome.reason.rawValue)"
                        case .missing: result = "unchanged"
                        case .unchanged, .notDetected: continue
                        }
                        auditLog.append(
                            IntegrationRepairRecord(
                                at: Date(),
                                previous: "provider.\(outcome.provider)",
                                outcome: result,
                                backupFileName: outcome.backupFileName,
                                trigger: trigger))
                    }
                }
                return guardian.evaluate(trigger: trigger).map(AppDelegate.repairNotice)
            })

        let model = AppModel(
            store: running.store, diagnostics: inputs, health: healthInputs,
            usageStream: running.usageStream,
            usageAccountMode: { providerID in
                SettingsModel.normalizedUsageMode(
                    settingsStore.usageAccountMode(for: providerID), for: providerID)
            },
            accountQuotaWindows: { [weak self] providerID in
                // The overview's in-memory reading; no file is read here.
                guard let account = self?.accountsModel?.account(forClientProvider: providerID),
                    case .current(.windows(let windows), let observedAt) = account.quota
                else { return nil }
                return (windows, observedAt)
            })
        if let rawMode = ProcessInfo.processInfo.environment["AISM_FUSION_MODE"],
            let mode = FusionRolloutMode(rawValue: rawMode)
        {
            model.setFusionRolloutMode(mode)
        }
        self.model = model

        let settingsModel = SettingsModel(
            settingsURL: config.settingsURL,
            providerHomeURL: config.providerHomeURL,
            relayInvocationSource: relayInvocationSource,
            settingsStore: settingsStore,
            loginStart: loginStartModel,
            onHotkeyChanged: { [weak self] config in
                // .unavailable, not .conflict: "no hotkey object yet" is not a
                // problem the user can solve by choosing another chord.
                guard let self else { return .unavailable }
                if let config { return self.hotkey?.rebind(to: config) ?? .unavailable }
                self.hotkey?.unregister()
                return .success
            },
            onHealthChanged: { [weak model] in
                guard let model else { return }
                Task { await model.refreshHealth(trigger: "manual", force: true) }
            },
            repairHistory: { auditLog.read().map(AppDelegate.repairNotice) },
            providerIntegrations: { inputs.providerIntegrations() })
        self.settingsModel = settingsModel
        self.accountsModel = makeAccountsModelForThisApp(model: model)

        let resolutionService = WindowResolutionService(
            adapters: { HostAdapters.makeAll() },
            permissionFreeWindows: {
                HostAdapters.permissionFreeWindowInventories()
            },
            isTrusted: { AXTrust.isTrusted() })
        self.resolutionService = resolutionService

        let axSettingsModel = AXSettingsModel(
            isTrusted: { AXTrust.isTrusted() },
            onTrustChanged: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.applyAXTrustState()
                    self.resolveNow()
                }
            })
        self.axSettingsModel = axSettingsModel
        self.screenRecordingSettingsModel = ScreenRecordingSettingsModel(
            preflight: { CGPreflightScreenCaptureAccess() })

        let navigationController = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { AXTrust.isTrusted() },
                isScreenRecordingTrusted: {
                    CGPreflightScreenCaptureAccess()
                },
                needsScreenRecording: { [weak self] storageKey in
                    self?.sessionNeedsScreenRecording(storageKey: storageKey)
                        ?? false
                },
                resolution: { [weak resolutionService] in resolutionService?.resolution(for: $0) },
                channels: { NavigationChannels.all() },
                channelTarget: {
                    [weak self, weak model, weak resolutionService]
                    storageKey, fingerprint in
                    let profile = HostCatalog.profile(bundleID: fingerprint.hostBundleID)
                    // The workspace comes from the SESSION, not from the window:
                    // a VS Code window exposes no path at all, which is exactly why
                    // the editor CLI needs the session's own root to address it.
                    let session =
                        self?.liveSessionContext(storageKey: storageKey)
                        ?? model?.sessionContexts()
                        .first { $0.identity.key.storageKey == storageKey }
                    let exactExistingWindow =
                        self?.exactEditorWorkspaceIsProven(
                            session: session,
                            fingerprint: fingerprint,
                            resolution: resolutionService?.resolution(for: storageKey)) ?? false
                    let resolvedProfile =
                        profile
                        ?? HostCatalog.profile(
                            bundleID: fingerprint.hostBundleID,
                            detectedFamily: .vsCodeFamily)
                    return NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: resolvedProfile?.id ?? "unknown",
                        family: resolvedProfile?.family ?? .terminalEmulator,
                        workspaceRoot: session?.workspaceRoot ?? session?.cwd,
                        tty: session?.tty,
                        exactExistingWindow: exactExistingWindow,
                        sessionIsLive: session?.isLive == true)
                },
                recoveryTarget: { [weak self] storageKey, resolution in
                    self?.navigationRecoveryTarget(
                        storageKey: storageKey, resolution: resolution)
                },
                bindTarget: { fingerprint in
                    await Task.detached {
                        WindowNavigator.bindTarget(fingerprint, budget: AXBudget())
                    }.value
                },
                observeFrontmost: {
                    await Task.detached {
                        WindowNavigator.observeFrontmost(budget: AXBudget())
                    }.value
                },
                markSeen: { [weak model] in model?.markSessionSeen(storageKey: $0, force: true) },
                feedback: { [weak model] in model?.showNavigationFeedback($0) },
                offerAcknowledge: { [weak model] in model?.offerAcknowledgement(storageKey: $0) },
                canAcknowledge: { [weak model] in model?.canAcknowledge(storageKey: $0) ?? false },
                windowLabel: { [weak resolutionService] in resolutionService?.windowLabels[$0] },
                requestTrust: { [weak self] storageKey in
                    self?.requestAccessibilityAndRetry(storageKey: storageKey)
                },
                requestScreenRecording: { _ in
                    _ = CGRequestScreenCaptureAccess()
                },
                refreshResolutions: { [weak self] in
                    await self?.resolveAndWait()
                },
                recordOutcome: { [weak model] record in
                    navigationLog.append(record)
                    model?.refreshNavigationOutcomes(navigationLog.summary())
                },
                captureOrigin: {
                    // The panel is a nonactivating accessory window, so clicking a
                    // signal does NOT make AISM frontmost: what is frontmost here is
                    // still the app the user was working in.
                    guard let front = NSWorkspace.shared.frontmostApplication,
                        front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                        let label = front.localizedName
                    else { return nil }
                    return NavigationOrigin(
                        bundleID: front.bundleIdentifier,
                        processIdentifier: front.processIdentifier,
                        label: label)
                },
                offerReturn: { [weak self] origin in
                    if let pid = origin.processIdentifier {
                        self?.navigationOrigin = NSRunningApplication(
                            processIdentifier: pid)
                    } else if let bundleID = origin.bundleID {
                        self?.navigationOrigin =
                            NSRunningApplication
                            .runningApplications(withBundleIdentifier: bundleID).first
                    } else {
                        self?.navigationOrigin = nil
                    }
                    self?.model?.offerReturn(to: origin.label)
                }))
        self.navigationController = navigationController

        self.axObserverBridge = AXObserverBridge(
            hostBundleIDs: KnownHosts.allBundleIDs,
            onResolveNeeded: { [weak self] in self?.resolveNow() })

        for name in [
            NSApplication.didChangeScreenParametersNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            let center =
                name == NSApplication.didChangeScreenParametersNotification
                ? NotificationCenter.default : NSWorkspace.shared.notificationCenter
            screenObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.resolutionService?.invalidate()
                        self?.resolveNow()
                    }
                })
        }

        axPollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let ax = self.axSettingsModel else { return }
                if ax.shouldPoll { ax.poll() }
            }
        }
        axSettingsModel.poll()

        // Slow reconciliation tick (spec section 3): AX observer events drive
        // the fast path, but a newly started session that arrives via the
        // event stream has no AX event of its own, so a low-frequency resolve
        // picks it up. 5 s stays well clear of the "not every 2 s" AX budget.
        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.resolveNow() }
        }
        // Events reach the UI by push (SessionStore.stateStream). This timer is
        // only for what changes with TIME and nothing else: a TTL expiring, a
        // status decaying to heuristic, a live session demoting to stale. At
        // 30 s the menu bar could show a decayed status for half a minute after
        // it stopped being true.
        //
        // An exact wake-up at each next projection deadline was designed and
        // reviewed; it needs mode-aware TTLs (legacy and fusion disagree on
        // runtimeAPI and OTel windows), repeats the O(n²) supersession scan per
        // publish, and adds a cancellable-task lifecycle to AppModel. Five
        // seconds removes most of the visible lag for none of that risk. The
        // rejected design is recorded in docs/roadmap.md.
        projectionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) {
            [weak self, weak model] _ in
            MainActor.assumeIsolated {
                model?.refresh()
                self?.repairMovedRelayIfNeeded(model: model)
            }
        }
        // Deliberately NOT folded into the tick above. The shadow log reads its
        // file on every call and only keeps one marker per calendar day, so a
        // faster cadence buys nothing and would just multiply main-thread I/O.
        shadowTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) {
            [weak model] _ in
            MainActor.assumeIsolated {
                if let model {
                    shadowLog.append(model.shadow)
                    codexShadowLog.append(model.shadowDiagnostics(provider: "codex"))
                }
            }
        }
        providerVersionTimer = Timer.scheduledTimer(
            withTimeInterval: 60, repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileProviderConfiguration()
                self?.refreshProviderVersions()
            }
        }
        refreshProviderVersions(force: true)
        // Retention purging runs in RunningServer.pumps now, at the same
        // cadence as `aism serve`, so there is nothing left to schedule here.

        self.statusController = StatusItemController(
            model: model,
            onToggle: { [weak self] in self?.panelController?.toggle() },
            onQuit: { NSApp.terminate(nil) },
            onDiagnostics: { [weak self] in self?.showDiagnostics() },
            onMarkAllSeen: { [weak model] in model?.markAllVisibleSeen() },
            onSettings: { [weak self] in self?.showSettings() },
            onCheckForUpdates: { [weak self] in self?.checkForUpdates() })

        // Panel and hotkey are wired in Tasks 14 and 15.
        wirePanelAndHotkey(model: model)

        Task {
            await model.start()
            self.resolveNow()
            // Trigger "launch": the first chance to notice and repair a relay
            // path whose target vanished while the app was not running.
            await model.refreshHealth(trigger: "launch", force: true)
            self.settingsModel?.refresh()
        }

        if !settingsStore.onboardingCompleted {
            showOnboarding()
        } else {
            // Only outside first-run: a fresh install has no opt-out to honour,
            // and stacking two dialogs on the first launch would be noise.
            offerProviderSetupAgainIfOptedOut(settingsStore)
        }
    }

    /// The user removed the hook integration in an earlier session. Ask once
    /// whether to set it up again, then never unprompted.
    ///
    /// Asking exists because both alternatives are worse: setting up silently
    /// ignores an explicit decision, and staying silent forever leaves the app
    /// inert with no way back that anyone would find.
    private func offerProviderSetupAgainIfOptedOut(_ settingsStore: SettingsStore) {
        switch ProviderSetupOptOutPolicy.onLaunch(
            optedOut: settingsStore.providerSetupOptedOut,
            reofferDeclined: settingsStore.providerSetupReofferDeclined
        ) {
        case .setUpAutomatically, .staySilent:
            return
        case .askWhetherToResume:
            break
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.text(
            "providerSetup.reoffer.title",
            default: "Integration wieder einrichten?")
        alert.informativeText = L10n.text(
            "providerSetup.reoffer.detail",
            default: "Die Hook-Integration wurde entfernt. Ohne sie meldet kein "
                + "Client seinen Sitzungsstatus, und die Anzeige bleibt leer. "
                + "AISessionMonitor richtet nichts von selbst wieder ein.")
        alert.addButton(
            withTitle: L10n.text(
                "providerSetup.reoffer.setUp", default: "Einrichten"))
        alert.addButton(
            withTitle: L10n.text(
                "providerSetup.reoffer.keepRemoved", default: "Entfernt lassen"))

        if alert.runModal() == .alertFirstButtonReturn {
            settingsStore.providerSetupReofferDeclined = false
            settingsModel?.installHooks()
        } else {
            // The opt-out stands; only the question is answered.
            settingsStore.providerSetupReofferDeclined = true
        }
        settingsModel?.refresh()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        axPollTimer?.invalidate()
        axPollTimer = nil
        reconcileTimer?.invalidate()
        reconcileTimer = nil
        projectionTimer?.invalidate()
        shadowTimer?.invalidate()
        projectionTimer = nil
        providerVersionTimer?.invalidate()
        providerVersionTimer = nil
        lifecycleObserver = nil
        versionTask?.cancel()
        versionTask = nil
        withdrawOTLP(lostBecause: nil)
        for token in screenObservers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        screenObservers.removeAll()
        axObserverBridge = nil
        resolutionService?.stop()
        WindowNavigator.reset()
        navigationTask?.cancel()
        navigationTask = nil
        pendingAccessibilityRetry = nil
        if let result = running?.shutdown() {
            logShutdownFailure(result)
        }
    }

    private var otlpTokenURL: URL {
        config.stateURL.deletingLastPathComponent()
            .appendingPathComponent("otlp-install-token")
    }

    /// Stops the receiver and takes back what pointed at it: the managed Codex
    /// block and the token file. Runs on quit, on a signal and when the
    /// listener fails after it was ready; `reason` is nil for a clean stop.
    /// A crash skips it; the next start deletes the token before its bind,
    /// and its reconcile replaces or removes the block.
    private func withdrawOTLP(lostBecause reason: String?) {
        guard let receiver = otlpReceiver else { return }
        receiver.stop()
        otlpReceiver = nil
        otlpInstallConfiguration = nil
        if let reason {
            otlpStartupError = "nach dem Start ausgefallen: \(reason)"
        }
        ProviderIntegrationManager.removeCodexOTelBlock(
            paths: ProviderConfigurationPaths(
                root: config.providerHomeURL, claude: config.settingsURL))
        OTLPCredentialStore.invalidate(at: otlpTokenURL)
        if reason != nil { model?.refreshProviderIntegrations() }
    }

    private func refreshProviderVersions(force: Bool = false) {
        guard versionTask == nil else {
            forceVersionRefresh = forceVersionRefresh || force
            return
        }
        let snapshot = versionCache
        versionTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                var cache = snapshot
                let versions = cache.refresh(force: force)
                return (cache, versions)
            }
            let (cache, detected) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            versionTask = nil
            versionCache = cache
            if forceVersionRefresh {
                forceVersionRefresh = false
                refreshProviderVersions(force: true)
                return
            }
            guard force || providerVersions != detected else { return }
            providerVersions = detected
            model?.refreshProviderIntegrations()
            model?.refresh()
            // Launch and wake already schedule their own health checks.
            guard !force, mayReconcileProviders else { return }
            await model?.refreshHealth(trigger: "providerVersionChange", force: true)
        }
    }

    private var mayReconcileProviders: Bool {
        guard config.automaticProviderSetup, let settingsStore else { return false }
        return ProviderSetupOptOutPolicy.mayReconcileUnattended(
            optedOut: settingsStore.providerSetupOptedOut,
            onboardingPending: settingsStore.integrationConsentPending)
    }

    private func reconcileProviderConfiguration() {
        Task { [weak self] in
            guard let self, providerVersionTimer != nil else { return }
            model?.refreshProviderIntegrations()
            model?.refresh()
            // Reconcile on EVERY tick, not only on a version change. Version
            // detection runs a foreign binary and can fail for reasons that
            // have nothing to do with whether a provider is configured; gating
            // the repair on it meant a provider installed while the app was
            // running stayed unconfigured until the next launch or wake. The
            // call is idempotent and keyed off the provider's config directory,
            // so a no-op tick writes nothing and logs nothing.
            guard mayReconcileProviders else { return }
            // Unattended, so it passes the write brake. IntegrationGuardian
            // bounds only the Claude repair it drives; this tick writes for six
            // providers and used to pass no brake at all.
            let outcomes = ProviderIntegrationManager.reconcile(
                paths: ProviderConfigurationPaths(
                    root: config.providerHomeURL,
                    claude: config.settingsURL),
                relayInvocation: config.relayInvocation,
                otlp: otlpInstallConfiguration,
                onlyDetected: true,
                writeGuard: .shared)
            // Only pay for a forced health refresh when the tick actually moved
            // something. A quiet minute must stay quiet, and a refused tick is
            // quiet by definition: it changed nothing.
            let reconciled = outcomes.contains {
                $0.state != .unchanged && $0.state != .notDetected
                    && $0.reason != .automaticWriteBudgetExhausted
            }
            guard reconciled else { return }
            await model?.refreshHealth(trigger: "providerReconciled", force: true)
        }
    }

    /// A bundle rename/move does not restart its process. Detect the vnode's
    /// new path cheaply on the existing five-second projection tick, then run
    /// the normal audited provider reconciliation exactly once for that path.
    private func repairMovedRelayIfNeeded(model: AppModel?) {
        let current = config.relayCommand
        guard current != observedRelayCommand else { return }
        observedRelayCommand = current
        Task { await model?.refreshHealth(trigger: "relayPathChange", force: true) }
    }

    private func presentStartupFailure(title: String, detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L10n.text("startup.dismiss", default: "Beenden"))
        alert.runModal()
        NSApp.terminate(nil)
    }

    /// Logout/shutdown deliver SIGTERM, bypassing AppKit-only cleanup. A
    /// dispatch signal source runs the same unlink on the main queue.
    public func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.withdrawOTLP(lostBecause: nil)
                    if let result = self?.running?.shutdown() {
                        self?.logShutdownFailure(result)
                        if case .persistenceFailed = result {
                            exit(1)
                        }
                    }
                }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func logShutdownFailure(_ result: ShutdownResult) {
        guard case .persistenceFailed(let revision, let issue) = result else {
            return
        }
        FileHandle.standardError.write(
            Data(
                "AISessionMonitor: unclean shutdown at revision \(revision): "
                    .appending(issue.rawValue)
                    .appending("\n")
                    .utf8))
    }

    /// The policy guard is the single production choke point for every window
    /// raise. Delayed AX grant, projection ticks, the reconcile timer, toast
    /// expiry, and pending-return cannot bypass it by adding a new caller.

    private func startNavigation(
        storageKey: String,
        trigger: NavigationActivationTrigger,
        pickedWindow: WindowToken? = nil
    ) {
        guard NavigationActivationPolicy.mayActivateWindow(from: trigger) else { return }
        guard model?.canNavigateSession(storageKey: storageKey) == true,
            let navigation = navigationController
        else { return }
        pendingAccessibilityRetry = nil
        navigationTask?.cancel()
        navigationTask = Task { [weak self] in
            if let pickedWindow {
                await navigation.navigate(
                    storageKey: storageKey, pickedWindow: pickedWindow)
            } else {
                await navigation.navigate(storageKey: storageKey)
            }
            guard !Task.isCancelled else { return }
            self?.navigationTask = nil
        }
    }

    private func perform(remedy: NavigationRemedy) {
        switch remedy {
        case .retry(let storageKey):
            startNavigation(storageKey: storageKey, trigger: .remedyClick)
        case .requestAccessibility(let storageKey):
            requestAccessibilityAndRetry(storageKey: storageKey)
        case .openAccessibilitySettings:
            AXTrust.openSystemSettings()
        case .requestScreenRecording(let storageKey):
            _ = CGRequestScreenCaptureAccess()
            startNavigation(storageKey: storageKey, trigger: .remedyClick)
        case .openScreenRecordingSettings:
            Self.openScreenRecordingSettings()
        case .openAutomationSettings:
            Self.openAutomationSettings()
        case .openInNewWindow(let storageKey):
            guard let destination = editorDestination(storageKey: storageKey) else {
                model?.showNavigationFeedback(
                    NavigationFeedback(
                        message: "Editor nicht eindeutig – App bitte manuell öffnen",
                        cause: .ambiguous,
                        primary: .retry(storageKey: storageKey),
                        secondary: acknowledgeRemedy(storageKey: storageKey)))
                return
            }
            Task { [weak self] in
                let opened = await EditorCLIChannel.openInNewWindow(
                    bundleID: destination.bundleID,
                    workspaceRoot: destination.workspaceRoot)
                guard let self else { return }
                if opened {
                    self.model?.showNavigationFeedback(
                        NavigationFeedback(
                            message: "Neues Fenster wird geöffnet",
                            cause: .unbound,
                            primary: .retry(storageKey: storageKey),
                            secondary: self.acknowledgeRemedy(storageKey: storageKey)))
                    self.resolveNow()
                } else {
                    self.model?.showNavigationFeedback(
                        NavigationFeedback(
                            message: "Neues Fenster konnte nicht geöffnet werden",
                            cause: .channelUnavailable,
                            primary: .retry(storageKey: storageKey),
                            secondary: self.acknowledgeRemedy(storageKey: storageKey)))
                }
            }
        case .selectWindowManually(let storageKey):
            // An ambiguous match lists its candidate windows; only the one
            // the user picks is raised. Without candidates (an unsupported
            // host such as cmux, JetBrains, kitty, WezTerm, Alacritty, Claude
            // Desktop, or Codex app, or a closed window) explain why instead
            // of hiding the panel silently (C7).
            let options =
                navigationController?.chooserOptions(
                    storageKey: storageKey) ?? []
            guard !options.isEmpty else {
                let session = model?.sessionContexts()
                    .first(where: { $0.identity.key.storageKey == storageKey })
                let hostName = session.flatMap {
                    HostWindowLabel.displayName(forProgram: $0.hostProgram)
                        ?? HostWindowLabel.hostName(fromProcessTree: $0.processTree)
                }
                model?.showNavigationFeedback(
                    NavigationController.manualSelectionUnavailableFeedback(
                        storageKey: storageKey,
                        hostDisplayName: hostName,
                        canAcknowledge: model?.canAcknowledge(storageKey: storageKey) == true))
                return
            }
            WindowChooserMenu.show(options: options) { [weak self] token in
                self?.startNavigation(
                    storageKey: storageKey, trigger: .remedyClick,
                    pickedWindow: token)
            }
        case .acknowledge(let storageKey):
            model?.showNavigationFeedback(nil)
            model?.markSessionSeen(storageKey: storageKey)
        }
    }

    /// "Als gesehen markieren" only where it would change the session.
    private func acknowledgeRemedy(storageKey: String) -> NavigationRemedy? {
        model?.canAcknowledge(storageKey: storageKey) == true
            ? .acknowledge(storageKey: storageKey)
            : nil
    }

    private func editorDestination(
        storageKey: String
    ) -> (bundleID: String, workspaceRoot: String)? {
        guard
            let session = model?.sessionContexts()
                .first(where: { $0.identity.key.storageKey == storageKey }),
            let root = session.workspaceRoot ?? session.cwd,
            !root.isEmpty
        else { return nil }

        if case .unique(let fingerprint, _, _)? =
            resolutionService?.resolution(for: storageKey),
            HostCatalog.profile(bundleID: fingerprint.hostBundleID)?.family
                == .vsCodeFamily
        {
            return (fingerprint.hostBundleID, root)
        }

        guard session.hostProgram == HostFamily.vsCodeFamily.rawValue else {
            return nil
        }
        let running = HostCatalog.profiles
            .filter { $0.family == .vsCodeFamily }
            .flatMap(\.bundleIDs)
            .filter {
                !NSRunningApplication.runningApplications(
                    withBundleIdentifier: $0
                ).isEmpty
            }
        guard running.count == 1, let bundleID = running.first else { return nil }
        return (bundleID, root)
    }

    /// A refused window-token resolution has exactly one recovery form: a
    /// confirmed-live Apple Terminal session with a structured TTY. The
    /// Terminal channel independently reads that selected TTY back. Other
    /// hosts get no application-only target and remain visibly refused.
    private func navigationRecoveryTarget(
        storageKey: String,
        resolution: WindowResolution?
    ) -> NavigationTarget? {
        guard let session = liveSessionContext(storageKey: storageKey),
            session.isLive,
            session.tty?.isEmpty == false
        else {
            return nil
        }
        let workspace = (session.workspaceRoot ?? session.cwd)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceOrNil = (workspace?.isEmpty == false) ? workspace : nil

        let ranked: [RankedCandidate]
        switch resolution {
        case .unique(let fingerprint, let score, let reasons):
            ranked = [
                RankedCandidate(
                    fingerprint: fingerprint, score: score, reasons: reasons)
            ]
        case .ambiguous(let candidates):
            ranked = candidates
        default:
            ranked = []
        }

        // The scored candidates may still identify one Terminal host even
        // when their individual window association is ambiguous.
        let hosts = Set(ranked.map(\.fingerprint.hostBundleID))
        if hosts.count == 1,
            let bundleID = hosts.first,
            let selected = ranked.first,
            let profile = HostCatalog.profile(bundleID: bundleID),
            profile.family == .appleTerminal
        {
            return NavigationTarget(
                fingerprint: selected.fingerprint,
                hostProfileID: profile.id,
                family: profile.family,
                workspaceRoot: workspaceOrNil,
                tty: session.tty,
                exactExistingWindow: false,
                sessionIsLive: session.isLive)
        }

        // The live process ancestry can identify Terminal without choosing an
        // AX candidate. TTY remains the only actuation identity.
        guard let host = resolveHostApplication(for: session),
            host.family == .appleTerminal
        else { return nil }
        return NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: host.bundleID,
                hostPID: host.pid,
                windowToken: WindowToken(rawValue: "terminal-tty-host:\(host.bundleID)"),
                workspaceToken: nil,
                capturedAt: Date()),
            hostProfileID: host.profileID,
            family: host.family,
            workspaceRoot: workspaceOrNil,
            tty: session.tty,
            exactExistingWindow: false,
            sessionIsLive: session.isLive)
    }

    /// Best known running host for a session without requiring a scored window.
    /// Prefers an ancestor in the process tree (any regular GUI app, including
    /// untabled forks like Conductor/Windsurf when they appear in the tree);
    /// falls back to a unique running app of the session's hostProgram family.
    private func resolveHostApplication(
        for session: SessionContext
    ) -> (bundleID: String, pid: Int32?, profileID: String, family: HostFamily)? {
        for pid in session.processTree.reversed() where pid > 0 {
            guard let app = NSRunningApplication(processIdentifier: pid),
                let bundleID = app.bundleIdentifier,
                app.activationPolicy == .regular
            else {
                continue
            }
            if let profile = HostCatalog.profile(bundleID: bundleID) {
                return (
                    bundleID: bundleID,
                    pid: pid,
                    profileID: profile.id,
                    family: profile.family
                )
            }
            // Untabled editor/terminal still gets activated by PID/bundle.
            let family = inferredFamily(
                bundleID: bundleID,
                hostProgram: session.hostProgram,
                executablePath: app.executableURL?.path)
            let profile =
                HostCatalog.profile(
                    bundleID: bundleID, detectedFamily: family)
                ?? HostProfile(
                    id: "host-\(bundleID)",
                    displayName: app.localizedName ?? bundleID,
                    bundleIDs: [bundleID],
                    family: family)
            return (
                bundleID: bundleID,
                pid: pid,
                profileID: profile.id,
                family: profile.family
            )
        }

        let family: HostFamily?
        switch session.hostProgram {
        case HostFamily.vsCodeFamily.rawValue: family = .vsCodeFamily
        case HostFamily.appleTerminal.rawValue: family = .appleTerminal
        case HostFamily.terminalEmulator.rawValue: family = .terminalEmulator
        default: family = nil
        }
        guard let family else { return nil }

        var running: [(bundleID: String, pid: Int32, profileID: String, family: HostFamily)] = []
        for profile in HostCatalog.profiles where profile.family == family {
            for bundleID in profile.bundleIDs {
                for app in NSRunningApplication.runningApplications(
                    withBundleIdentifier: bundleID)
                where app.activationPolicy == .regular {
                    running.append(
                        (
                            bundleID: bundleID,
                            pid: app.processIdentifier,
                            profileID: profile.id,
                            family: profile.family
                        ))
                }
            }
        }
        if let match = running.first(where: { session.processTree.contains($0.pid) }) {
            return (
                bundleID: match.bundleID,
                pid: match.pid,
                profileID: match.profileID,
                family: match.family
            )
        }
        guard running.count == 1, let only = running.first else { return nil }
        return (
            bundleID: only.bundleID,
            pid: only.pid,
            profileID: only.profileID,
            family: only.family
        )
    }

    /// Best-effort family for untabled hosts in the agent process tree.
    private func inferredFamily(
        bundleID: String,
        hostProgram: String?,
        executablePath: String?
    ) -> HostFamily {
        if hostProgram == HostFamily.vsCodeFamily.rawValue { return .vsCodeFamily }
        if hostProgram == HostFamily.appleTerminal.rawValue { return .appleTerminal }
        if hostProgram == HostFamily.terminalEmulator.rawValue { return .terminalEmulator }
        let haystack = (bundleID + " " + (executablePath ?? "")).lowercased()
        if haystack.contains("terminal") || haystack.contains("iterm")
            || haystack.contains("warp") || haystack.contains("ghostty")
            || haystack.contains("alacritty") || haystack.contains("kitty")
        {
            return .terminalEmulator
        }
        // Cursor, VS Code, Antigravity, Windsurf, Conductor, Trae, … share the
        // Electron editor shape for activation purposes.
        return .vsCodeFamily
    }

    /// The editor CLI is destructive when the path is not already open. These
    /// are the only accepted proofs.
    ///
    /// Session liveness and a real workspace directory are necessary but not
    /// sufficient. The resolution must additionally be unique and carry a
    /// direct workspace or window-locator proof; ancestry and project names
    /// are never an editor-reuse proof.
    private func exactEditorWorkspaceIsProven(
        session: SessionContext?,
        fingerprint: WindowFingerprint,
        resolution: WindowResolution?
    ) -> Bool {
        guard let session,
            let process = session.identity.process,
            LibprocProcessProbe().isAlive(process),
            let root = session.workspaceRoot ?? session.cwd,
            !root.isEmpty,
            let profile = HostCatalog.profile(bundleID: fingerprint.hostBundleID)
                ?? HostCatalog.profile(
                    bundleID: fingerprint.hostBundleID,
                    detectedFamily: .vsCodeFamily),
            !profile.verifiedVersionPrefixes.contains("\u{0}never")
        else {
            return false
        }
        var isDirectory: ObjCBool = false
        let workspaceIsDirectory =
            FileManager.default.fileExists(
                atPath: root, isDirectory: &isDirectory) && isDirectory.boolValue
        return EditorWorkspaceRecoveryPolicy.permitsExactReuse(
            resolution: resolution,
            target: fingerprint,
            family: profile.family,
            sessionProcessIsLive: true,
            workspaceIsDirectory: workspaceIsDirectory)
    }

    private func liveSessionContext(storageKey: String) -> SessionContext? {
        guard
            let session = model?.sessionContexts()
                .first(where: { $0.identity.key.storageKey == storageKey })
        else {
            return nil
        }
        return liveEnriched(session)
    }

    private func liveSessionContexts() -> [SessionContext] {
        model?.sessionContexts().map(liveEnriched) ?? []
    }

    private func sessionNeedsScreenRecording(storageKey: String) -> Bool {
        guard !CGPreflightScreenCaptureAccess(),
            let session = liveSessionContext(storageKey: storageKey)
        else {
            return false
        }
        if session.hostProgram == HostFamily.vsCodeFamily.rawValue {
            return true
        }
        return HostCatalog.profiles
            .filter { $0.family == .vsCodeFamily }
            .flatMap(\.bundleIDs)
            .contains(where: { bundleID in
                NSRunningApplication.runningApplications(
                    withBundleIdentifier: bundleID
                )
                .contains(where: {
                    session.processTree.contains($0.processIdentifier)
                })
            })
    }

    /// Refreshes ancestry from the live process on every resolution/click.
    /// Persisted metadata remains useful evidence, but a partial local-source
    /// observation can no longer make the editor disappear until the next
    /// provider hook happens to fire.
    private func liveEnriched(_ context: SessionContext) -> SessionContext {
        guard let process = context.identity.process,
            LibprocProcessProbe().isAlive(process)
        else { return context }
        let liveTree = ProcessAncestryProbe().ancestry(ofPID: process.pid)
        guard !liveTree.isEmpty else { return context }
        var enriched = context
        enriched.processTree = liveTree
        if enriched.hostProgram == nil,
            HostCatalog.profiles
                .filter({ $0.family == .vsCodeFamily })
                .flatMap(\.bundleIDs)
                .contains(where: { bundleID in
                    NSRunningApplication.runningApplications(
                        withBundleIdentifier: bundleID
                    )
                    .contains(where: {
                        liveTree.contains($0.processIdentifier)
                    })
                })
        {
            enriched.hostProgram = HostFamily.vsCodeFamily.rawValue
        }
        return enriched
    }

    // Overridden/extended in Task 14 (panel) and Task 15 (hotkey). The base
    // version does nothing so the app builds before those tasks land.
    /// Accounts use only documented sources (ADR-021): provider login
    /// commands in Terminal, documented status commands, Keychain keys and
    /// documented balance endpoints.
    /// The accounts model wired to this app's settings window for the browser
    /// hand-off (hide while a browser sign-in runs, restore without activation).
    private func makeAccountsModelForThisApp(model: AppModel) -> AccountsModel {
        Self.makeAccountsModel(
            home: config.providerHomeURL, model: model,
            keychainService: config.paths.keychainService,
            settingsStore: settingsStore,
            managedRootsApplicationSupport: config.paths.dataRoot,
            hideSettings: { [weak self] in self?.settingsController?.hideForBrowserHandoff() },
            restoreSettings: { [weak self] in self?.settingsController?.restoreAfterBrowserHandoff() })
    }

    /// Child environment for a catalog provider command. `command` selects
    /// the overlay (`muse` sets `MUSE_NO_AUTO_UPDATE`); other commands add
    /// nothing on top of the constrained PATH.
    nonisolated static func providerProcessEnvironment(
        executablePath: String, command: String
    ) -> [String: String] {
        ProviderVersionDetector.executionEnvironment(
            executablePath: executablePath, command: command)
    }

    /// `open` arguments for a Terminal sign-in, plus the environment `open`
    /// itself runs with when the command has an overlay. `--env` is how that
    /// overlay reaches the launched application. `-n` starts a new Terminal
    /// instance so an already-running Terminal does not drop the variable.
    /// A command without an overlay keeps the previous arguments and inherits
    /// the parent environment.
    /// `runsProgram` false opens the window alone: `open` cannot pass
    /// arguments to a file Terminal runs, so a documented command line
    /// (`muse login`) is shown to the user instead of a bare program start.
    /// That window is always a fresh instance (`-n`, open(1)): a plain
    /// `open -a Terminal` would only activate a running Terminal, maybe
    /// with an interactive program in front and no shell to type into.
    nonisolated static func terminalLaunch(
        executablePath: String, command: String, runsProgram: Bool = true
    ) -> (arguments: [String], environment: [String: String]?) {
        let environment = providerProcessEnvironment(
            executablePath: executablePath, command: command)
        let overlay = ProviderVersionDetector.providerEnvironmentOverlay(command: command)
        var arguments = ["-a", "Terminal"]
        if !overlay.isEmpty || !runsProgram {
            arguments.insert("-n", at: 0)
        }
        if !overlay.isEmpty {
            for key in overlay.keys.sorted() {
                if let value = environment[key] {
                    arguments.append(contentsOf: ["--env", "\(key)=\(value)"])
                }
            }
        }
        if runsProgram { arguments.append(executablePath) }
        return (arguments, overlay.isEmpty ? nil : environment)
    }

    /// Builds a POSIX-quoted Terminal command line for a catalog subcommand
    /// login (`muse login`, `agy acp --login`, `opencode auth login`,
    /// `vibe --setup`). Uses only the resolved binary path, static catalog
    /// tokens, and provider overlay variables via `/usr/bin/env` — never user
    /// input, and rejects control characters in the path.
    nonisolated static func terminalAutoRunCommand(
        executablePath: String, command: String
    ) -> String? {
        guard !executablePath.isEmpty,
            !executablePath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
            let descriptor = UsageAccountCatalog.all.first(where: {
                $0.signInCapability.command == command && $0.terminalSignInCommand.count > 1
            })
        else { return nil }
        func quote(_ token: String) -> String {
            "'" + token.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let overlay = ProviderVersionDetector.providerEnvironmentOverlay(command: command)
        var parts: [String] = []
        if !overlay.isEmpty {
            parts.append(quote("/usr/bin/env"))
            parts.append(
                contentsOf: overlay.keys.sorted().compactMap { key in
                    overlay[key].map { quote("\(key)=\($0)") }
                })
        }
        parts.append(quote(executablePath))
        parts.append(contentsOf: descriptor.terminalSignInCommand.dropFirst().map(quote))
        return parts.joined(separator: " ")
    }

    static func makeAccountsModel(
        home: URL, model: AppModel,
        keychainService: String = KeychainSecretStore.service,
        settingsStore: SettingsStore? = nil,
        managedRootsApplicationSupport: URL? = nil,
        hideSettings: @escaping @MainActor () -> Void = {},
        restoreSettings: @escaping @MainActor () -> Void = {}
    ) -> AccountsModel {
        let resolvedHomePath: (String) -> String = { relativePath in
            home.appendingPathComponent(relativePath).path
        }
        let processEnvironment: (String, String, [String: String]) -> [String: String] = {
            path, command, overlay in
            var environment = providerProcessEnvironment(executablePath: path, command: command)
            environment["HOME"] = home.path
            for (key, value) in overlay { environment[key] = value }
            return environment
        }
        return AccountsModel(
            environment: .init(
                secrets: KeychainSecretStore(service: keychainService),
                fetcher: AccountBalanceFetcher(),
                executablePath: { ProviderVersionDetector.executablePath(named: $0) },
                runStatus: { path, arguments in
                    let command = URL(fileURLWithPath: path).lastPathComponent == "muse" ? "muse" : nil
                    return await Task.detached(priority: .utility) {
                        ProviderVersionDetector.runProbe(
                            executablePath: path, arguments: arguments, timeout: 5,
                            command: command,
                            environmentOverlay: ["HOME": home.path]
                        ).map {
                            (
                                exitCode: $0.exitCode,
                                stdout: String(decoding: $0.stdout, as: UTF8.self),
                                stderr: String(decoding: $0.stderr, as: UTF8.self)
                            )
                        }
                    }.value
                },
                homeFileExists: { relativePath in
                    FileManager.default.fileExists(atPath: resolvedHomePath(relativePath))
                },
                homeFileFingerprint: { relativePath in
                    CredentialFileMetadata(path: resolvedHomePath(relativePath))?.fingerprint
                },
                claudeSnapshot: {
                    let url = ClaudeQuotaFile.url(home: home)
                    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                        let size = attributes[.size] as? Int, size <= ClaudeQuotaFile.maxBytes,
                        let data = try? Data(contentsOf: url)
                    else { return nil }
                    return ClaudeQuotaFile.decode(data)
                },
                codexWindows: { [weak model] in model?.freshestQuotaWindows(providerID: "codex") },
                // One pass over Codex's own session logs per refresh: the last
                // windows (when no session is live) and the last reported plan.
                codexLogs: { CodexQuotaFile.report(home: home) },
                homeFileModified: { relativePath in
                    CredentialFileMetadata(path: resolvedHomePath(relativePath))?.modified
                },
                codexLiveQuota: { [home] path in
                    // Codex answers with its own credential; AISM reads no token
                    // and opens no connection (ADR-021 amendment 2026-10-07).
                    // HOME is the provider home, so Codex reads the same
                    // `~/.codex` the rest of this model looks at.
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    return await CodexAppServerQuota.read(
                        executablePath: path, environment: environment,
                        workingDirectory: home,
                        clientVersion: Bundle.main.object(
                            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
                },
                claudeLiveQuota: { [home] path in
                    // Claude Code answers `get_usage` with its own credential;
                    // AISM reads no token and opens no connection, and no model
                    // turn starts (ADR-021 amendment 2026-10-08). The probe runs
                    // in its own directory so its roster entry is never shown as
                    // a session.
                    let directory = ClaudeUsageQuota.probeDirectory(home: home)
                    guard
                        (try? FileManager.default.createDirectory(
                            at: directory, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o700])) != nil
                    else { return nil }
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    return await ClaudeUsageQuota.read(
                        executablePath: path, environment: environment, workingDirectory: directory)
                },
                antigravitySnapshot: { [home] in
                    let url = AntigravityQuotaFile.url(home: home)
                    guard
                        let data = LocalFileSystem.live.readSmallFile(
                            url, AntigravityQuotaFile.maxBytes),
                        let snapshot = AntigravityQuotaFile.decode(data)
                    else { return nil }
                    let windows = AntigravityQuotaFile.usageWindows(from: snapshot)
                    guard !windows.isEmpty else { return nil }
                    return (windows: windows, observedAt: snapshot.observedDate)
                },
                antigravityLiveQuota: { [home] path in
                    // Antigravity CLI answers `/usage` with its own credential;
                    // no model turn starts (ADR-021 amendment 2026-11-25).
                    let directory = AntigravityUsageQuota.probeDirectory(home: home)
                    guard
                        (try? FileManager.default.createDirectory(
                            at: directory, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o700])) != nil
                    else { return nil }
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    return await AntigravityUsageQuota.read(
                        executablePath: path, environment: environment, workingDirectory: directory)
                },
                museLiveQuota: { [home] path in
                    let environment = ProviderVersionDetector.executionEnvironment(
                        executablePath: path, command: "muse")
                    guard
                        case .reading(let reading)? = await MuseUsageQuota.read(
                            executablePath: path, home: home, environment: environment)
                    else { return nil }
                    return reading
                },
                providerFacts: { [weak model] providerID in
                    // Grok documents no quota; its own local files say what the
                    // newest live session used and whether a rate limit hit.
                    providerID == "grok" ? model?.liveUsageFacts(providerID: providerID) : nil
                },
                sessionModelTokens: { [weak model] prefix in
                    // Tokens of live sessions on the balance provider's own
                    // models, from any client (ADR-020, amendment 2026-10-08).
                    model?.liveModelTokens(modelPrefix: prefix)
                },
                runLogin: { path, arguments, command, handle in
                    await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: processEnvironment(path, command, [:]),
                        workingDirectory: home, handle: handle)
                },
                runLogout: { path, arguments, command in
                    await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: processEnvironment(path, command, [:]),
                        workingDirectory: home, timeout: AccountsModel.signOutTimeout)
                },
                runKeyHandOver: { path, arguments, payload in
                    // The key rides on stdin only (ADR-021 A1); the arguments
                    // and environment are the same as for the plain login.
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    return await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: environment,
                        workingDirectory: home, timeout: AccountsModel.signOutTimeout,
                        stdinPayload: payload)
                },
                settingsStore: settingsStore,
                managedRootsApplicationSupport: managedRootsApplicationSupport,
                providerHomePath: home.path,
                runStatusWithEnvironment: { path, arguments, overlay in
                    let command = URL(fileURLWithPath: path).lastPathComponent == "muse" ? "muse" : nil
                    var merged = ["HOME": home.path]
                    for (key, value) in overlay { merged[key] = value }
                    return await Task.detached(priority: .utility) {
                        ProviderVersionDetector.runProbe(
                            executablePath: path, arguments: arguments, timeout: 5,
                            command: command,
                            environmentOverlay: merged
                        ).map {
                            (
                                exitCode: $0.exitCode,
                                stdout: String(decoding: $0.stdout, as: UTF8.self),
                                stderr: String(decoding: $0.stderr, as: UTF8.self)
                            )
                        }
                    }.value
                },
                runLoginWithEnvironment: { path, arguments, command, overlay, handle in
                    await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: processEnvironment(path, command, overlay),
                        workingDirectory: home, handle: handle)
                },
                runLogoutWithEnvironment: { path, arguments, command, overlay in
                    await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: processEnvironment(path, command, overlay),
                        workingDirectory: home, timeout: AccountsModel.signOutTimeout)
                },
                runKeyHandOverWithEnvironment: { path, arguments, payload, overlay in
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    for (key, value) in overlay { environment[key] = value }
                    return await CLILoginRunner.run(
                        executablePath: path, arguments: arguments,
                        environment: environment,
                        workingDirectory: home, timeout: AccountsModel.signOutTimeout,
                        stdinPayload: payload)
                },
                codexLiveQuotaWithEnvironment: { [home] path, overlay in
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    for (key, value) in overlay { environment[key] = value }
                    return await CodexAppServerQuota.read(
                        executablePath: path, environment: environment,
                        workingDirectory: home,
                        clientVersion: Bundle.main.object(
                            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
                },
                claudeLiveQuotaWithEnvironment: { [home] path, overlay in
                    let directory = ClaudeUsageQuota.probeDirectory(home: home)
                    guard
                        (try? FileManager.default.createDirectory(
                            at: directory, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o700])) != nil
                    else { return nil }
                    var environment = ProviderVersionDetector.executionEnvironment(executablePath: path)
                    environment["HOME"] = home.path
                    for (key, value) in overlay { environment[key] = value }
                    return await ClaudeUsageQuota.read(
                        executablePath: path, environment: environment, workingDirectory: directory)
                },
                codexLogsAtRoot: { rootURL in CodexQuotaFile.report(codexHome: rootURL) },
                fileExistsAtPath: { FileManager.default.fileExists(atPath: $0) },
                fileFingerprintAtPath: { CredentialFileMetadata(path: $0)?.fingerprint },
                fileModifiedAtPath: { CredentialFileMetadata(path: $0)?.modified },
                onAccountsReady: { [weak model] accounts in
                    model?.attachAccountQuotaPolicy { [weak accounts] providerID in
                        accounts?.hoverQuotaGate(forClientProvider: providerID) ?? .unchecked
                    }
                    model?.attachUsageSamplesObserver { [weak accounts] in
                        accounts?.syncLiveProviderFacts()
                    }
                },
                onAccountsStateChanged: { [weak model] in
                    model?.refreshUsagePresentation()
                },
                openTerminal: { path, command, runsProgram in
                    // Subcommand routes (`muse login`, `agy acp --login`, etc.)
                    // run directly in Terminal via osascript argv (no AppleScript
                    // interpolation, no user input), falling back to a blank
                    // Terminal window if Automation permission is unavailable.
                    let autoRun =
                        runsProgram
                        ? nil
                        : terminalAutoRunCommand(
                            executablePath: path, command: command)
                    let launch = terminalLaunch(
                        executablePath: path, command: command, runsProgram: runsProgram)
                    return await Task.detached {
                        if let autoRun {
                            // nosemgrep: aism-process-construction -- /usr/bin/osascript passes the static catalog command via argv, no interpolation, no secrets
                            let osa = Process()
                            // nosemgrep: aism-process-runs-shell-or-interpreter -- fixed AppleScript passes shell-quoted static catalog command via argv, no AppleScript interpolation, no user input, no secrets
                            osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                            osa.arguments = [
                                "-e", "on run argv",
                                "-e", "tell application \"Terminal\"",
                                "-e", "do script (item 1 of argv)",
                                "-e", "activate",
                                "-e", "end tell",
                                "-e", "end run",
                                "--", autoRun,
                            ]
                            if (try? osa.run()) != nil {
                                osa.waitUntilExit()
                                if osa.terminationStatus == 0 { return true }
                            }
                        }
                        // nosemgrep: aism-process-construction -- /usr/bin/open -a Terminal with the catalog executable path, optional --env from the provider overlay, no shell, no key
                        let open = Process()
                        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                        open.arguments = launch.arguments
                        if let environment = launch.environment { open.environment = environment }
                        do { try open.run() } catch { return false }
                        open.waitUntilExit()
                        return open.terminationStatus == 0
                    }.value
                },
                startOAuthListener: { state in
                    await OAuthLoopbackListener.start(expectedState: state)
                },
                openOpenRouterSignIn: { port, challenge, state in
                    OpenRouterSignInOpener.open(port: port, challenge: challenge, state: state)
                },
                openSignInPage: { SignInPageOpener.open($0) },
                yieldActivation: {
                    // Not an AISM window or a hide: just stop being the active
                    // app, so the page the browser opens next comes to the front.
                    NSApp.deactivate()
                },
                hideSettings: hideSettings,
                restoreSettings: restoreSettings))
    }

    /// What the global hotkey does: toggle whichever panel is current when it
    /// fires. Resolved late so a panel built after the hotkey is still reached.
    static func panelToggle(_ panel: @escaping () -> PanelController?) -> () -> Void {
        { panel()?.toggle() }
    }

    func wirePanelAndHotkey(model: AppModel) {
        let positionURL = config.stateURL.deletingLastPathComponent()
            .appendingPathComponent("panel-position.json")
        let actions = PanelActions(
            openSettings: { [weak self] in self?.showSettings() },
            openProviderSettings: { [weak self] in self?.showSettings(pane: .providers) },
            navigate: { [weak self] storageKey in
                self?.startNavigation(storageKey: storageKey, trigger: .sessionRowClick)
            },
            markSeen: { [weak model] storageKey in
                model?.markSessionSeen(storageKey: storageKey)
            },
            performNavigationRemedy: { [weak self] remedy in
                self?.perform(remedy: remedy)
            },
            // Clicking the header hint is the explicit user action the system
            // prompt requires, so ask for the permission and open the pane
            // rather than dropping the user in app settings to find it.
            openAccessibilitySettings: {
                AXTrust.requestWithPrompt()
                AXTrust.openSystemSettings()
            },
            returnToOrigin: { [weak self] in
                guard let self else { return }
                // Clear first: whether the app still accepts activation or has
                // quit in the meantime, the offer has been used up either way.
                self.model?.clearReturn()
                guard let origin = self.navigationOrigin, !origin.isTerminated else { return }
                if !origin.activate(options: []) {
                    _ = WindowNavigator.activateApp(
                        target: WindowFingerprint(
                            hostBundleID: origin.bundleIdentifier ?? "",
                            hostPID: origin.processIdentifier,
                            windowToken: WindowToken(rawValue: ""),
                            workspaceToken: nil,
                            capturedAt: Date()))
                }
            })
        let store = self.settingsStore ?? SettingsStore(backing: UserDefaultsKeyValueStore())
        let accounts = accountsModel ?? makeAccountsModelForThisApp(model: model)
        accountsModel = accounts
        let panelController = PanelController(
            model: model, accounts: accounts, positionURL: positionURL, actions: actions,
            settings: settingsModel)
        self.panelController = panelController
        usageButtonCancellable = settingsModel?.$showsUsageButton
            .removeDuplicates()
            .sink { [weak panelController] shows in
                MainActor.assumeIsolated { panelController?.setShowsUsageButton(shows) }
            }
        // Development and test register no default chord: only a chord the
        // user recorded in that environment's own domain is bound.
        let launchHotkey = store.effectiveHotkey(defaultEnabled: config.paths.hotkeyEnabledByDefault)
        let hotkey = GlobalHotkey(
            identifier: 1, config: launchHotkey,
            handler: Self.panelToggle { [weak self] in self?.panelController })
        self.hotkey = hotkey
        // Settings must not show a chord as live that never registered.
        if launchHotkey != nil {
            settingsModel?.reportRegistration(hotkey.lastRegistrationResult)
        }
    }

    /// Rebuilds session contexts from the current model state and resolves.
    /// resolveNow without the fire-and-forget: the navigation flow needs the
    /// fresh verdict before it decides what to tell the user.
    func resolveAndWait() async {
        guard let model, let service = resolutionService else { return }
        await service.resolve(sessions: liveSessionContexts()).value
        model.updateAXHostLines(service.hostLines)
    }

    func resolveNow(forceHostInventory: Bool = false) {
        guard let model, let service = resolutionService else { return }
        if axSettingsModel?.poll(notify: false) == true {
            applyAXTrustState()
        }
        let contexts = liveSessionContexts()
        // A five-second AX/host inventory has no navigation value while there
        // is no session to resolve. Diagnostics can explicitly force one
        // inventory pass when the user opens it.
        guard
            Self.shouldRunWindowResolution(
                sessionCount: contexts.count,
                forceHostInventory: forceHostInventory)
        else {
            service.invalidate()
            model.updateAXHostLines([])
            return
        }
        let resolveTask = service.resolve(sessions: contexts)
        Task { [weak model, weak service] in
            await resolveTask.value
            guard let model, let service else { return }
            model.updateAXHostLines(service.hostLines)
        }
    }

    private func applyAXTrustState() {
        let granted = axSettingsModel?.state == .granted
        model?.setAXTrustDenied(!granted)
        if granted {
            axObserverBridge?.attachToRunningHosts()
            switch NavigationActivationPolicy.onAccessibilityGranted(
                hasPendingRetry: pendingAccessibilityRetry != nil)
            {
            case .clearPendingOnly:
                pendingAccessibilityRetry = nil
            case .ignore:
                break
            }
        } else {
            axObserverBridge?.detachAll()
            // Not reset(): the window-server inventory needs no permission and
            // must outlive the loss of one, or the app stops being able to name
            // windows precisely because it was told it may not ask.
            WindowNavigator.discardAccessibilityEntries()
        }
    }

    private func requestAccessibilityAndRetry(storageKey: String) {
        pendingAccessibilityRetry = storageKey
        AXTrust.requestWithPrompt()
        // Store the key only so a later grant can clear it; a later grant
        // never navigates. If trust is already true on this click, navigate now.
        if AXTrust.isTrusted() {
            pendingAccessibilityRetry = nil
            startNavigation(storageKey: storageKey, trigger: .remedyClick)
        }
    }

    func showDiagnostics() {
        guard let model else { return }
        resolveNow(forceHostInventory: true)
        if diagnosticsController == nil {
            diagnosticsController = DiagnosticsWindowController(model: model)
        }
        diagnosticsController?.show()
    }

    func showSettings(pane: SettingsPane? = nil) {
        guard let settingsModel, let accountsModel, let axSettingsModel,
            let screenRecordingSettingsModel
        else { return }
        if let pane { settingsModel.request(pane) }
        if settingsController == nil {
            settingsController = SettingsWindowController(
                model: settingsModel,
                accounts: accountsModel,
                ax: axSettingsModel,
                screenRecording: screenRecordingSettingsModel,
                product: ProductIdentity.from(bundle: .main, environment: config.environment),
                stateURL: config.stateURL,
                actions: SettingsActions(
                    requestAccessibility: { AXTrust.requestWithPrompt() },
                    openAccessibilitySettings: { AXTrust.openSystemSettings() },
                    requestScreenRecording: { [weak self] in
                        _ = CGRequestScreenCaptureAccess()
                        self?.screenRecordingSettingsModel?.refresh()
                    },
                    openScreenRecordingSettings: { Self.openScreenRecordingSettings() },
                    openAutomationSettings: { Self.openAutomationSettings() },
                    openLoginItemSettings: { SMAppServiceLoginItem.openSystemSettings() },
                    revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                    copyToPasteboard: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    },
                    openSupport: { [weak self] in self?.openSupport() },
                    openOnboarding: { [weak self] in self?.showOnboarding() },
                    checkForUpdates: { [weak self] in self?.checkForUpdates() },
                    resetPanelPosition: { [weak self] in self?.panelController?.resetPosition() },
                    clearSessionData: { [weak model] in
                        guard let model else { return false }
                        let cleared = await model.clearSessionData()
                        await model.refreshHealth(force: true)
                        return cleared
                    },
                    hoverUsageProviders: { [weak self] in
                        SettingsModel.hoverUsageProviders(
                            sessionProviderIDs: self?.model?.sessionProviderIDs ?? [],
                            keyStoredProviderIDs: AccountsModel.storedKeyProviderIDs(
                                self?.accountsModel?.accounts ?? []))
                    }))
        }
        settingsController?.show()
    }

    private func checkForUpdates() {
        if updateCheckController == nil {
            let environment = config.environment
            updateCheckController = UpdateCheckController(
                currentIdentity: { ProductIdentity.from(bundle: .main, environment: environment) }
            )
        }
        updateCheckController?.checkForUpdates()
    }

    private func showOnboarding() {
        guard let settingsModel, let axSettingsModel, let screenRecordingSettingsModel,
            let settingsStore, let sessionStore = running?.store
        else { return }
        if onboardingController == nil {
            let config = self.config
            let selfTestService = OnboardingSelfTestService(
                settingsURL: config.settingsURL,
                relayInvocation: config.relayInvocation,
                socketPath: config.socketPath,
                persistenceHealth: { await sessionStore.health })
            // Consent is applied when the tools page is left. Claude is
            // installed by the settings model itself; the other detected tools
            // follow through the regular reconcile, which by then sees the
            // persisted step and no longer holds back (the task runs after the
            // synchronous step change).
            let integration = SettingsModelOnboardingIntegration(
                model: settingsModel,
                reconcileProviders: { [weak self] in
                    Task { await self?.model?.refreshHealth(trigger: "manual", force: true) }
                })
            let accessibilityRequests = PermissionRequestRouter()
            let screenRecordingRequests = PermissionRequestRouter()
            // Same accounts model the settings window uses. Onboarding shows
            // each tool's sign-in state, so it must not pass an empty list.
            let accounts: AccountsModel
            if let existing = accountsModel {
                accounts = existing
            } else if let appModel = self.model {
                accounts = makeAccountsModelForThisApp(model: appModel)
                accountsModel = accounts
            } else {
                return
            }
            onboardingController = OnboardingWindowController(
                model: settingsModel,
                accounts: accounts,
                ax: axSettingsModel,
                screenRecording: screenRecordingSettingsModel,
                settingsStore: settingsStore,
                selfTestService: selfTestService,
                integration: integration,
                actions: OnboardingActions(
                    requestAccessibility: {
                        switch accessibilityRequests.route(isGranted: AXTrust.isTrusted()) {
                        case .systemPrompt: AXTrust.requestWithPrompt()
                        case .systemSettings: AXTrust.openSystemSettings()
                        }
                    },
                    requestScreenRecording: { [weak self] in
                        switch screenRecordingRequests.route(
                            isGranted: CGPreflightScreenCaptureAccess())
                        {
                        case .systemPrompt: _ = CGRequestScreenCaptureAccess()
                        case .systemSettings: Self.openScreenRecordingSettings()
                        }
                        self?.screenRecordingSettingsModel?.refresh()
                    },
                    openAccessibilitySettings: { AXTrust.openSystemSettings() },
                    openScreenRecordingSettings: { Self.openScreenRecordingSettings() },
                    openAutomationSettings: { Self.openAutomationSettings() },
                    openLoginItemSettings: { SMAppServiceLoginItem.openSystemSettings() },
                    openSettings: { [weak self] pane in self?.showSettings(pane: pane) }),
                onComplete: { [weak settingsModel] in
                    settingsModel?.loginStart.onboardingDidComplete()
                })
        }
        onboardingController?.show()
    }

    static func openAutomationSettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Same pane the navigation remedy opens, named once.
    static func openScreenRecordingSettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }

    private func openSupport() {
        guard let url = URL(string: "mailto:yannik_huber@gmx.de?subject=AISM%20Feedback") else { return }
        NSWorkspace.shared.open(url)
    }
}
