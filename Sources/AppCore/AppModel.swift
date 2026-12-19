import Foundation
import Combine
import DomainCore
import SessionStoreKit
import ServerKit
import SessionSourceKit
import UIModel
import InstallerKit
import Persistence
import AdapterCore

public struct TelemetryDiagnostics: Equatable, Sendable {
    public var acceptedRequests: Int
    public var rejectedRequests: Int
    public var parserErrors: Int
    public var acceptedEvents: Int
    /// OTLP connections closed on arrival because the receiver was full.
    public var droppedCapacity: Int
    public var lastSuccessfulObservation: Date?
    public var lastError: String?

    public init(
        acceptedRequests: Int = 0,
        rejectedRequests: Int = 0,
        parserErrors: Int = 0,
        acceptedEvents: Int = 0,
        droppedCapacity: Int = 0,
        lastSuccessfulObservation: Date? = nil,
        lastError: String? = nil
    ) {
        self.acceptedRequests = acceptedRequests
        self.rejectedRequests = rejectedRequests
        self.parserErrors = parserErrors
        self.acceptedEvents = acceptedEvents
        self.droppedCapacity = droppedCapacity
        self.lastSuccessfulObservation = lastSuccessfulObservation
        self.lastError = lastError
    }
}

/// Injected sources for the diagnostics view. Closures keep AppModel free of
/// AppKit / system-permission calls so it stays unit-testable.
public struct DiagnosticsInputs {
    public var socketPath: String
    public var listening: () -> Bool
    public var serverDiagnostics: () -> ServerDiagnostics
    public var accessibilityTrusted: () -> Bool
    public var hooksInstalled: () -> Bool
    public var hotkeyStatus: () -> HotkeyDiagnosticsStatus
    public var providerIntegrations: () -> [ProviderIntegrationResult]
    public var telemetryDiagnostics: () -> TelemetryDiagnostics
    /// Fixed for the lifetime of the process: the signature is read once from
    /// the running bundle.
    public var signingStatus: SigningStatusValue
    /// Fixed package provenance from the signed bundle.
    public var productIdentity: ProductIdentity

    public init(
        socketPath: String,
        listening: @escaping () -> Bool,
        serverDiagnostics: @escaping () -> ServerDiagnostics,
        accessibilityTrusted: @escaping () -> Bool,
        hooksInstalled: @escaping () -> Bool,
        hotkeyStatus: @escaping () -> HotkeyDiagnosticsStatus,
        providerIntegrations: @escaping () -> [ProviderIntegrationResult] = { [] },
        telemetryDiagnostics: @escaping () -> TelemetryDiagnostics = {
            TelemetryDiagnostics()
        },
        signingStatus: SigningStatusValue = .unknown,
        productIdentity: ProductIdentity = ProductIdentity(
            version: "Entwicklungsbuild", build: "lokal",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Entwicklung")
    ) {
        self.socketPath = socketPath
        self.listening = listening
        self.serverDiagnostics = serverDiagnostics
        self.accessibilityTrusted = accessibilityTrusted
        self.hooksInstalled = hooksInstalled
        self.hotkeyStatus = hotkeyStatus
        self.providerIntegrations = providerIntegrations
        self.telemetryDiagnostics = telemetryDiagnostics
        self.signingStatus = signingStatus
        self.productIdentity = productIdentity
    }

}

/// Injected sources for the on-demand health snapshot. Deliberately separate
/// from DiagnosticsInputs: these closures hit the filesystem (settings.json,
/// persistence health) and must never run on the 1 s panel timer.
public struct HealthInputs {
    public var persistenceHealth: () async -> PersistenceHealth
    public var persistenceRecovery: () async -> PersistenceRecovery?
    public var hookStatus: () -> HookInstaller.HookInstallationStatus
    public var integrationStatus: () -> IntegrationStatus
    public var loginStartState: () -> LoginStartState
    /// Runs the unattended integration repair and returns what it did, or nil
    /// when the integration was already healthy. Called BEFORE the status
    /// closures above so a refresh reports the repaired state, not the broken
    /// one it just fixed.
    public var repairIntegration: (String) -> RepairNotice?

    public init(
        persistenceHealth: @escaping () async -> PersistenceHealth,
        persistenceRecovery: @escaping () async -> PersistenceRecovery? = { nil },
        hookStatus: @escaping () -> HookInstaller.HookInstallationStatus,
        integrationStatus: @escaping () -> IntegrationStatus,
        loginStartState: @escaping () -> LoginStartState,
        repairIntegration: @escaping (String) -> RepairNotice? = { _ in nil }
    ) {
        self.persistenceHealth = persistenceHealth
        self.persistenceRecovery = persistenceRecovery
        self.hookStatus = hookStatus
        self.integrationStatus = integrationStatus
        self.loginStartState = loginStartState
        self.repairIntegration = repairIntegration
    }
}

/// What `AccountsModel` knows about a provider's subscription quota eligibility
/// for the session hover card. Prevents stale file or pre-login sample windows
/// from leaking after sign-out, account switch, or API-billing login.
public enum AccountHoverQuotaGate: Equatable, Sendable {
    /// Not yet checked or check failed: keep existing sample/account fallback.
    case unchecked
    /// Signed in for subscription limits. When `observedAfter` is set, any
    /// live sample observed at or before that instant belongs to an earlier
    /// sign-in and is ignored.
    case allowSubscription(observedAfter: Date?)
    /// Signed in via API billing or explicitly told no subscription limit exists
    /// (`claudeNoLimitAt != nil`, Claude Console/API method, Codex API key):
    /// suppress subscription windows and show session tokens in `.auto` mode.
    case suppressSubscriptionUseTokens
    /// Signed out or client missing: suppress stale subscription windows.
    case signedOut
}

/// MainActor view model bridging the SessionStore actor to the AppKit layer.
/// It consumes the store's ordered AsyncStream (single consumer) and publishes
/// the pure UIModel projections.
@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var statusItem: StatusItemModel
    @Published public private(set) var rows: [SessionRowModel]
    /// Expanded board projection (rows and legend). Updated with `rows`.
    @Published public private(set) var board: SessionBoardSnapshot = .empty
    @Published public private(set) var diagnostics: DiagnosticsModel
    @Published public private(set) var health: HealthSnapshot?
    @Published public private(set) var fusion = FusionDiagnostics(
        suppressedOverrides: 0, decayedStatuses: 0, expiredBindings: 0)
    @Published public private(set) var providerIntegrations: [ProviderIntegrationResult] = []
    @Published public private(set) var telemetry = TelemetryDiagnostics()
    @Published public private(set) var shadow = ShadowFusionDiagnostics()
    /// What the recorded jump attempts say. Empty until the first click.
    @Published public private(set) var navigationOutcomes =
        NavigationOutcomeSummary(records: [])
    /// nil while sessions are visible; otherwise the reason the panel is empty.
    @Published public private(set) var emptyState: EmptyStateKind? = .noSessions
    @Published public private(set) var navigationFeedback: NavigationFeedback?
    /// Storage key of a session whose navigation just failed. The panel offers
    /// acknowledgement for it, so a session whose window cannot be found is
    /// never stuck as unseen (FUNC-004).
    @Published public private(set) var pendingAcknowledgement: String?
    /// Name of the app the user was in before the last verified jump, offered
    /// as a way back for a few seconds. A jump takes the screen away from
    /// whatever was there; this makes that reversible instead of asking the
    /// user to confirm the jump twice before it happens.
    @Published public private(set) var pendingReturn: String?
    @Published public private(set) var axHostLines: [HostStatusLine] = []
    @Published public private(set) var axTrustDenied = false

    /// Invalidates a pending return timeout when a newer offer replaces it.
    private var returnGeneration: UInt64 = 0

    /// Memoised session aggregation. See `SessionAggregationCache` for why the
    /// key is the apply counter plus the session count.
    private let displayPipeline: SessionDisplayProjectionPipeline
    /// Keeps the rail still between ticks (PanelOrderLatch). Only
    /// `publishDisplayProjection` advances it, so the second projection used
    /// for session lookups cannot disturb the frozen order.
    private var panelOrderLatch = PanelOrderLatch()
    private var isPointerOverRailDot = false
    /// Allowlisted chat titles at projection time (Claude / Grok / Codex).
    private let sessionLabelResolver: SessionLabelResolver
    private var projectedSensorCounts: [String: Int] = [:]
    private var projectedLastObserved: [String: Date] = [:]

    /// Last file-derived provider configuration and when it was read.
    private var cachedProviderConfiguration: [ProviderIntegrationResult]?
    private var providerConfigurationReadAt: Date?

    private let store: SessionStore
    private let inputs: DiagnosticsInputs
    private let healthInputs: HealthInputs?
    private let now: () -> Date
    private var currentState: MonitorState = .empty
    private var pendingState: MonitorState?
    private var pendingUsageSamples: [String: SessionUsageSample]?
    private var lastPublishedEventIDs: Set<String> = []
    private var streamTask: Task<Void, Never>?
    private var pendingDisplayUpdate: Task<Void, Never>?
    private var pendingDisplayNeedsDiagnostics = false
    private let displayCoalesceInterval: TimeInterval
    /// Observable counter for diagnostics and tests: number of display
    /// projection passes executed by this model.
    public private(set) var displayProjectionCount: Int = 0
    /// Serial tail for user-triggered store mutations. Keeping the tail makes
    /// ordering explicit and gives tests/callers a deterministic drain barrier.
    private var pendingStoreMutation: Task<Void, Never>?
    /// Sticky: the last repair stays visible in Health after the integration
    /// itself is healthy again, so an unattended write never goes unnoticed.
    private var lastRepair: RepairNotice?
    private var lastHealthRefreshAt: Date?
    /// Readable so diagnostics can state which projection is on screen.
    public private(set) var rolloutMode: FusionRolloutMode = .shadow

    /// Latest usage samples per storage key. Derived display data on its own
    /// in-memory channel — never persisted, never session truth (ADR-020).
    private var usageSamples: [String: SessionUsageSample] = [:]
    private var usageTask: Task<Void, Never>?
    private let usageStream: AsyncStream<[String: SessionUsageSample]>?
    private let usageAccountMode: (String) -> UsageAccountMode
    /// The provider account's quota reading the usage overview holds in
    /// memory (`AccountsModel`), keyed by session provider id. No file I/O:
    /// the hover card compares it with the live session sample and shows the
    /// newer one, so hover and overview never disagree.
    private let accountQuotaWindows: @MainActor (String) -> (windows: [UsageWindow], observedAt: Date)?
    /// Gate supplied by `AccountsModel` so hover cards honor sign-out, switch,
    /// `claudeNoLimitAt`, and Codex API-key login states.
    private var accountQuotaPolicy: @MainActor (String) -> AccountHoverQuotaGate
    /// Notified immediately when `mergeUsageSamples` updates live usage facts.
    private var usageSamplesObserver: (@MainActor () -> Void)?
    private let timeZone: TimeZone

    /// Minimum spacing between unforced health rebuilds.
    static let healthRefreshInterval: TimeInterval = 5
    /// Coalescing window for asynchronous state/usage bursts before running a
    /// display projection pass. Zero disables coalescing (immediate publish).
    public nonisolated static let defaultDisplayCoalesceInterval: TimeInterval = 0.05
    /// A live session's quota older than this no longer feeds the overview's
    /// Codex account reading (`freshestQuotaWindows`), which then reads the
    /// newest rollout file instead. The hover card shows older values too,
    /// dimmed with their age, exactly as the overview does.
    static let usageQuotaFreshnessInterval = UsageOverviewPresenter.staleAfter

    public init(
        store: SessionStore,
        diagnostics inputs: DiagnosticsInputs,
        health healthInputs: HealthInputs? = nil,
        now: @escaping () -> Date = { Date() },
        sessionLabelResolver: SessionLabelResolver = SessionLabelResolver(),
        usageStream: AsyncStream<[String: SessionUsageSample]>? = nil,
        usageAccountMode: @escaping (String) -> UsageAccountMode = { _ in .auto },
        accountQuotaWindows: @escaping @MainActor (String) -> (windows: [UsageWindow], observedAt: Date)? = { _ in nil },
        accountQuotaPolicy: @escaping @MainActor (String) -> AccountHoverQuotaGate = { _ in .unchecked },
        timeZone: TimeZone = .current,
        displayCoalesceInterval: TimeInterval = AppModel.defaultDisplayCoalesceInterval
    ) {
        self.store = store
        self.inputs = inputs
        self.healthInputs = healthInputs
        self.now = now
        self.sessionLabelResolver = sessionLabelResolver
        self.usageStream = usageStream
        self.usageAccountMode = usageAccountMode
        self.accountQuotaWindows = accountQuotaWindows
        self.accountQuotaPolicy = accountQuotaPolicy
        self.timeZone = timeZone
        self.displayCoalesceInterval = Self.sanitizedDisplayCoalesceInterval(displayCoalesceInterval)
        self.displayPipeline = SessionDisplayProjectionPipeline(
            sessionLabelProvider: sessionLabelResolver)
        self.statusItem = StatusItemProjection.make([], now: now())
        self.rows = []
        self.diagnostics = AppModel.makeDiagnostics(inputs: inputs, now: now())
    }

    /// Attaches the `AccountsModel` hover-quota gate after initialization.
    public func attachAccountQuotaPolicy(
        _ policy: @escaping @MainActor (String) -> AccountHoverQuotaGate
    ) {
        accountQuotaPolicy = policy
        publishDisplayProjection()
    }

    /// Attaches a listener notified right away when live usage samples arrive
    /// so `AccountsModel` refreshes Grok facts without waiting 75 seconds.
    public func attachUsageSamplesObserver(_ observer: @escaping @MainActor () -> Void) {
        usageSamplesObserver = observer
    }

    /// Re-projects hover usage right away after account state changes.
    public func refreshUsagePresentation() {
        publishDisplayProjection()
    }

    /// Primes the UI with the current (recovered) snapshot, then consumes the
    /// ordered state stream. Prime + stream together guarantee the recovered
    /// set is visible at launch without waiting for an event.
    public func start() async {
        currentState = await store.snapshot()
        applyDisplayUpdate(includeDiagnostics: true)
        let stream = store.stateStream
        streamTask = Task { [weak self] in
            for await state in stream {
                guard let self else { break }
                let latestKnown = self.pendingState ?? self.currentState
                if state != latestKnown {
                    self.pendingState = state
                    self.scheduleDisplayUpdate(includeDiagnostics: true)
                }
                if self.healthInputs != nil { await self.refreshHealth() }
            }
        }
        if let usageStream {
            usageTask = Task { [weak self] in
                for await samples in usageStream {
                    guard let self else { break }
                    self.mergeUsageSamples(samples)
                }
            }
        }
    }

    public func stop() {
        streamTask?.cancel()
        streamTask = nil
        usageTask?.cancel()
        usageTask = nil
        pendingDisplayUpdate?.cancel()
        pendingDisplayUpdate = nil
        pendingDisplayNeedsDiagnostics = false
        pendingState = nil
        pendingUsageSamples = nil
    }

    /// Usage arrives as a full snapshot of what the driver currently knows.
    /// Replacing (not merging) is what lets usage leave the hover card
    /// when the source no longer reports it.
    private func mergeUsageSamples(_ samples: [String: SessionUsageSample]) {
        let latestKnown = pendingUsageSamples ?? usageSamples
        guard samples != latestKnown else { return }
        pendingUsageSamples = samples
        scheduleDisplayUpdate(includeDiagnostics: false)
    }

    /// Waits until every store mutation enqueued before this call has
    /// completed. This is primarily a lifecycle/test barrier; it does not wait
    /// for the long-lived state stream.
    public func drainPendingWork() async {
        await pendingStoreMutation?.value
    }

    /// Recompute time-derived projections (durations) without a new event;
    /// driven by a 1 s timer only while the panel is visible.
    public func refresh() {
        pendingDisplayUpdate?.cancel()
        pendingDisplayUpdate = nil
        pendingDisplayNeedsDiagnostics = false
        if let nextState = pendingState {
            pendingState = nil
            currentState = nextState
        }
        var usageChanged = false
        if let nextUsage = pendingUsageSamples {
            pendingUsageSamples = nil
            usageSamples = nextUsage
            usageChanged = true
        }
        publishDisplayProjection()
        recordNewlyPublishedEvents()
        let nextDiagnostics = AppModel.makeDiagnostics(inputs: inputs, now: now())
        if diagnostics != nextDiagnostics {
            diagnostics = nextDiagnostics
        }
        let nextTelemetry = inputs.telemetryDiagnostics()
        if telemetry != nextTelemetry {
            telemetry = nextTelemetry
        }
        recomputeProviderIntegrations()
        recomputeFusion()
        recomputeEmptyState()
        if usageChanged {
            usageSamplesObserver?()
        }
    }

    public func performMaintenance() async {
        await store.performMaintenance()
        refresh()
        await refreshHealth()
    }

    /// Explicit "mark all as seen" command (status-item menu). Opening the
    /// panel no longer marks anything; acknowledging is always a user action.
    public func markAllVisibleSeen() {
        let targets = displaySessions().filter {
            $0.lifecycle != .closed
                && $0.attention == .unseen
                && $0.activity == .turnFinished
                && !$0.statusIsSubagentDerived
        }
        guard !targets.isEmpty else { return }
        let stamp = now()
        let store = store
        enqueueStoreMutation {
            for session in targets {
                let event = SessionEvent(
                    eventID: UUID().uuidString, schemaVersion: 1, source: .ui,
                    observedAt: stamp, receivedAt: stamp,
                    observation: SessionObservation(key: session.key), kind: .markSeen)
                await store.apply(event)
            }
        }
    }

    /// Row click: acknowledge exactly one session. Changes attention only;
    /// activity, confidence and lifecycle stay untouched (reducer invariant).
    /// `force` lets a VERIFIED navigation re-confirm an already-seen session,
    /// skipping the unseen guard.
    public func markSessionSeen(storageKey: String, force: Bool = false) {
        let effectiveByKey = Dictionary(
            uniqueKeysWithValues:
                displaySessions().map { ($0.key.storageKey, $0) })
        guard let session = effectiveByKey[storageKey],
            session.lifecycle != .closed,
            !session.statusIsSubagentDerived,
            force || session.attention == .unseen
        else { return }
        let stamp = now()
        let store = store
        let key = session.key
        enqueueStoreMutation {
            let event = SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .ui,
                observedAt: stamp, receivedAt: stamp,
                observation: SessionObservation(key: key), kind: .markSeen)
            await store.apply(event)
        }
    }

    private func enqueueStoreMutation(
        _ operation: @escaping @Sendable () async -> Void
    ) {
        let previous = pendingStoreMutation
        pendingStoreMutation = Task {
            await previous?.value
            await operation()
        }
    }

    /// Invalidates a pending feedback timeout when a newer toast replaces it.
    private var feedbackGeneration: UInt64 = 0

    /// Shows jump feedback. Non-nil toasts auto-clear: informational pulses
    /// (~1.5 s) and actionable remedies (~3.5 s). A newer click replaces the
    /// generation and cancels the old timer so nothing sticks on the rail.
    public func showNavigationFeedback(_ feedback: NavigationFeedback?) {
        navigationFeedback = feedback
        feedbackGeneration &+= 1
        let generation = feedbackGeneration
        guard let feedback else {
            pendingAcknowledgement = nil
            return
        }
        let nanos: UInt64
        if feedback.isInformational {
            nanos = 1_500_000_000
        } else if feedback.primary?.holdsAttention == true
            || feedback.secondary?.holdsAttention == true
        {
            nanos = 8_000_000_000
        } else {
            nanos = 3_500_000_000
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, self.feedbackGeneration == generation else { return }
            self.navigationFeedback = nil
        }
    }

    /// A verified jump moved the user away from `label`. Offer the way back for
    /// a short while, then let it expire: a stale back button pointing at an
    /// app the user has long left would be worse than none.
    ///
    /// Four seconds, the same as the failure toast, and for the same reason:
    /// the panel is 52 pt tall, so any bottom overlay sits on top of the
    /// session rail. The offer is worth that for a moment and not for longer.
    public func offerReturn(to label: String) {
        pendingReturn = label
        let generation = returnGeneration &+ 1
        returnGeneration = generation
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.returnGeneration == generation else { return }
            self.pendingReturn = nil
        }
    }

    /// The offer was taken or has become meaningless. Kept separate from the
    /// timeout so a second jump cannot resurrect the first one's offer.
    public func clearReturn() {
        returnGeneration &+= 1
        pendingReturn = nil
    }

    /// Navigation refused or failed: offer the fallback, but only where there
    /// is actually something to acknowledge.
    public func offerAcknowledgement(storageKey: String) {
        pendingAcknowledgement = canAcknowledge(storageKey: storageKey) ? storageKey : nil
    }

    /// True when "Als gesehen markieren" would change this session: it is
    /// unseen, not working and not subagent-derived. Navigation feedback asks
    /// this before offering the button, because `markSessionSeen` silently
    /// ignores every other session.
    public func canAcknowledge(storageKey: String) -> Bool {
        rows.first { $0.id == storageKey }?.canAcknowledge == true
    }

    /// Child-derived aggregate status has no retained exact member binding.
    /// Refuse navigation at the model boundary so every UI surface follows the
    /// same rule even if a stale view still delivers a click.
    public func canNavigateSession(storageKey: String) -> Bool {
        rows.first { $0.id == storageKey }?.canNavigate == true
    }

    public func updateAXHostLines(_ lines: [HostStatusLine]) {
        if axHostLines != lines {
            axHostLines = lines
        }
    }

    /// Reflects whether AX trust is currently denied; drives the panel hint.
    public func setAXTrustDenied(_ denied: Bool) {
        if axTrustDenied != denied {
            axTrustDenied = denied
        }
    }

    /// User-initiated deletion from Settings. A boolean result keeps the UI
    /// independent from persistence error types while preserving actor order.
    public func clearSessionData() async -> Bool {
        do {
            try await store.clearSessionData()
            return true
        } catch {
            return false
        }
    }

    /// Visible sessions as correlation inputs (identity, cwd, process tree).
    public func sessionContexts() -> [SessionContext] {
        currentState.sessions.values
            .filter { record in
                if case .ended = record.evidence.liveness.assessment { return false }
                return true
            }
            .map { record in
                SessionContext(
                    identity: record.identity,
                    cwd: record.evidence.metadata.cwd,
                    workspaceRoot: record.evidence.metadata.workspaceRoot,
                    tty: record.evidence.metadata.tty,
                    processTree: record.evidence.metadata.processTree,
                    hostWindowToken: record.evidence.metadata.hostWindowToken,
                    parentPID: record.evidence.metadata.parentPID,
                    hostProgram: record.evidence.metadata.hostProgram,
                    isLive: record.evidence.liveness.assessment == .live)
            }
    }

    private static func sanitizedDisplayCoalesceInterval(_ interval: TimeInterval) -> TimeInterval {
        guard interval.isFinite, interval > 0 else { return 0 }
        let maxSeconds = Double(Int64.max / 2) / 1_000_000_000
        return min(interval, maxSeconds)
    }

    private static func displayCoalesceNanoseconds(_ interval: TimeInterval) -> UInt64 {
        guard interval.isFinite, interval > 0 else { return 0 }
        let scaled = interval * 1_000_000_000
        let maxSafeNanos = Double(Int64.max / 2)
        guard scaled.isFinite, scaled > 0 else { return 0 }
        return UInt64(min(scaled, maxSafeNanos))
    }

    private func scheduleDisplayUpdate(includeDiagnostics: Bool) {
        pendingDisplayNeedsDiagnostics = pendingDisplayNeedsDiagnostics || includeDiagnostics
        guard displayCoalesceInterval > 0 else {
            flushPendingDisplayUpdate()
            return
        }
        guard pendingDisplayUpdate == nil else { return }
        let nanos = Self.displayCoalesceNanoseconds(displayCoalesceInterval)
        guard nanos > 0 else {
            flushPendingDisplayUpdate()
            return
        }
        pendingDisplayUpdate = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.flushPendingDisplayUpdate()
        }
    }

    private func flushPendingDisplayUpdate() {
        pendingDisplayUpdate?.cancel()
        pendingDisplayUpdate = nil
        let includeDiagnostics = pendingDisplayNeedsDiagnostics
        pendingDisplayNeedsDiagnostics = false
        if let nextState = pendingState {
            pendingState = nil
            currentState = nextState
        }
        var usageChanged = false
        if let nextUsage = pendingUsageSamples {
            pendingUsageSamples = nil
            usageSamples = nextUsage
            usageChanged = true
        }
        applyDisplayUpdate(includeDiagnostics: includeDiagnostics)
        if usageChanged {
            usageSamplesObserver?()
        }
    }

    private func applyDisplayUpdate(includeDiagnostics: Bool) {
        publishDisplayProjection()
        recordNewlyPublishedEvents()
        if includeDiagnostics {
            let nextDiagnostics = AppModel.makeDiagnostics(inputs: inputs, now: now())
            if diagnostics != nextDiagnostics {
                diagnostics = nextDiagnostics
            }
            let nextTelemetry = inputs.telemetryDiagnostics()
            if telemetry != nextTelemetry {
                telemetry = nextTelemetry
            }
            recomputeProviderIntegrations()
            // Fusion and shadow diagnostics are deliberately NOT recomputed here.
            // Each shadow sample runs both projections for every record, so doing
            // it per event tripled the cost of the read path to feed two counters
            // that are only read by the diagnostics view and by the 30 s shadow
            // log — both of which go through `refresh()`.
            recomputeEmptyState()
        }
    }

    private func recordNewlyPublishedEvents() {
        for eventID in currentState.recentEventIDs where !lastPublishedEventIDs.contains(eventID) {
            TimingLog.shared.record("ui-published", id: eventID)
        }
        lastPublishedEventIDs = Set(currentState.recentEventIDs)
    }

    private func recomputeFusion() {
        let stamp = now()
        // The displayed set, not the aggregated one: comparing shadow against
        // rows the panel does not render measured a different population than
        // the one the rollout gate is about.
        let records = displayPipeline.displayedRecords(
            for: currentState, mode: rolloutMode)
        var fusionTotal = FusionDiagnostics(
            suppressedOverrides: 0, decayedStatuses: 0, expiredBindings: 0)
        var shadowTotal = ShadowFusionDiagnostics()
        for record in records {
            fusionTotal = fusionTotal + SessionProjector.diagnostics(record, now: stamp)
            shadowTotal = shadowTotal + SessionProjector.shadowDiagnostics(record, now: stamp)
        }
        if fusion != fusionTotal {
            fusion = fusionTotal
        }
        if shadow != shadowTotal {
            shadow = shadowTotal
        }
    }

    public func shadowDiagnostics(provider: String) -> ShadowFusionDiagnostics {
        let stamp = now()
        return
            displayPipeline
            .displayedRecords(for: currentState, mode: rolloutMode)
            .filter { $0.identity.key.provider == provider }
            .reduce(into: ShadowFusionDiagnostics()) { result, record in
                result = result + SessionProjector.shadowDiagnostics(record, now: stamp)
            }
    }

    /// How long a provider's INSTALLED configuration may be assumed unchanged.
    ///
    /// Reading it means parsing four provider config files. Sampling the
    /// running app found that on the one-second display timer, where it was
    /// 76 % of the timer's cost, for values that only change when the user
    /// installs, repairs or updates a provider. All three of those call
    /// `refreshProviderIntegrations(force: true)`.
    static let providerConfigurationTTL: TimeInterval = 30

    /// One pass over the session table instead of one per provider. With four
    /// configured providers the old shape walked every record four times and
    /// built four intermediate arrays.
    ///
    /// The counters below stay live on every call; only the file-derived part
    /// is cached, so the panel never shows a stale session count.
    private func recomputeProviderIntegrations(force: Bool = false) {
        let channelEvidence = providerChannelEvidence()
        let nextIntegrations = configuredProviderIntegrations(force: force).map { input in
            var value = input
            value.lastSuccessfulObservation = projectedLastObserved[input.provider]
            value.observedSensors = projectedSensorCounts[input.provider] ?? 0
            value.channels = value.channels.map { channel in
                guard let evidence = channelEvidence[input.provider]?[channel.channel],
                    evidence.count > 0
                else { return channel }
                var observed = channel
                observed.state = .observed
                observed.reason = .none
                observed.lastObservedAt = evidence.lastObservedAt
                observed.evidenceCount = evidence.count
                return observed
            }
            return value
        }
        if providerIntegrations != nextIntegrations {
            providerIntegrations = nextIntegrations
        }
    }

    private struct ChannelEvidence {
        var count = 0
        var lastObservedAt = Date.distantPast
    }

    private func providerChannelEvidence()
        -> [String: [ProviderIntegrationChannel: ChannelEvidence]]
    {
        var result: [String: [ProviderIntegrationChannel: ChannelEvidence]] = [:]
        func add(
            provider: String,
            sensor: SensorKind,
            observedAt: Date
        ) {
            guard let channel = Self.integrationChannel(for: sensor) else { return }
            var evidence = result[provider]?[channel] ?? ChannelEvidence()
            evidence.count += 1
            evidence.lastObservedAt = max(evidence.lastObservedAt, observedAt)
            result[provider, default: [:]][channel] = evidence
        }
        for record in currentState.sessions.values {
            let provider = record.identity.key.provider
            for evidence in record.evidence.statusLedger.values {
                add(
                    provider: provider,
                    sensor: evidence.sensor.kind,
                    observedAt: evidence.observedAt)
            }
            for evidence in record.evidence.livenessLedger.values {
                add(
                    provider: provider,
                    sensor: evidence.sensor.kind,
                    observedAt: evidence.observedAt)
            }
        }
        return result
    }

    private static func integrationChannel(
        for sensor: SensorKind
    ) -> ProviderIntegrationChannel? {
        switch sensor {
        case .runtimeAPI: return .controlledRuntime
        case .nativeHook: return .hooks
        case .openTelemetry: return .otel
        case .localArtifact: return .localRecovery
        case .process: return .processLiveness
        case .window, .userInterface, .system, .unknown: return nil
        }
    }

    private func configuredProviderIntegrations(force: Bool) -> [ProviderIntegrationResult] {
        let stamp = now()
        if !force, let cached = cachedProviderConfiguration,
            let readAt = providerConfigurationReadAt,
            stamp.timeIntervalSince(readAt) < Self.providerConfigurationTTL
        {
            return cached
        }
        let fresh = inputs.providerIntegrations()
        cachedProviderConfiguration = fresh
        providerConfigurationReadAt = stamp
        return fresh
    }

    /// Re-reads the provider configuration now. Call after anything that can
    /// change it: a repair, an install, a detected version change.
    public func refreshProviderIntegrations() {
        recomputeProviderIntegrations(force: true)
    }

    public func refreshNavigationOutcomes(_ summary: NavigationOutcomeSummary) {
        if navigationOutcomes != summary {
            navigationOutcomes = summary
        }
    }

    /// The diagnostics window's content, projected fresh from current state on
    /// every read. `DiagnosticsView` reads this instead of reaching into eight
    /// separate published properties itself, which is what let the formatting
    /// move out to `DiagnosticsProjection` — a pure function the render
    /// harness and unit tests can call without a live model.
    public var diagnosticsSections: [DiagnosticsSection] {
        let stamp = now()
        let visibility = displayPipeline.visibilityCounts(for: currentState, mode: rolloutMode, now: stamp)
        return DiagnosticsProjection.sections(
            diagnostics: diagnostics, fusion: fusion, navigationOutcomes: navigationOutcomes,
            rolloutMode: rolloutMode, shadow: shadow, telemetry: telemetry,
            providerIntegrations: providerIntegrations, health: health, axHostLines: axHostLines,
            now: stamp) + [DiagnosticsProjection.visibilitySection(visibility)]
    }

    /// The support report behind "Kopieren" and "Sichern …": the allowlisted,
    /// redacted projection of `diagnosticsSections` (see `DiagnosticsExport`).
    /// `homeDirectory` is injectable for tests only.
    public func diagnosticsExportText(
        homeDirectory: String = DiagnosticsExportHost.homeDirectory
    ) -> String {
        DiagnosticsExport.text(
            context: DiagnosticsExportContext(
                product: inputs.productIdentity,
                operatingSystem: DiagnosticsExportHost.operatingSystem,
                architecture: DiagnosticsExportHost.architecture,
                homeDirectory: homeDirectory,
                generatedAt: now()),
            sections: diagnosticsSections)
    }

    public func setFusionRolloutMode(_ mode: FusionRolloutMode) {
        rolloutMode = mode
        refresh()
    }

    private func publishDisplayProjection() {
        displayProjectionCount += 1
        let stamp = now()
        let projection = displayPipeline.project(
            currentState, mode: rolloutMode, now: stamp)
        // The newest quota is read once per provider per projection, and only
        // for a row that needs it (never in API mode), not once per row.
        var quotaByProvider: [String: QuotaReading?] = [:]
        let presentedRows = projection.rows.map { sourceRow in
            var row = sourceRow
            row.usage = makeUsagePresentation(for: sourceRow, now: stamp) { providerID in
                if let cached = quotaByProvider[providerID] { return cached }
                let quota = newestQuota(providerID: providerID, now: stamp)
                quotaByProvider[providerID] = .some(quota)
                return quota
            }
            return row
        }
        if statusItem != projection.statusItem {
            statusItem = projection.statusItem
        }
        let arrangedRows = panelOrderLatch.arrange(
            presentedRows, now: stamp, frozen: isPointerOverRailDot)
        if rows != arrangedRows {
            rows = arrangedRows
        }
        projectedSensorCounts = projection.providerSensorCounts
        projectedLastObserved = projection.providerLastObserved
        publishBoardProjection(rows: arrangedRows)
    }

    /// Provider ids of the sessions on screen, for the settings that list
    /// only providers the user actually runs.
    public var sessionProviderIDs: Set<String> {
        Set(rows.compactMap { $0.id.split(separator: "#", maxSplits: 1).first.map(String.init) })
    }

    /// True while the pointer rests on a rail dot (or its hover card): the
    /// dots already shown keep their order, so none moves under the cursor.
    public func setPointerOverRailDot(_ inside: Bool) {
        isPointerOverRailDot = inside
    }

    private func publishBoardProjection(rows: [SessionRowModel]) {
        let nextBoard = SessionBoardProjection.snapshot(rows: rows)
        if board != nextBoard {
            board = nextBoard
        }
    }

    /// Joins one hovered session with session-local counters and the newest
    /// exact provider-account quota. No quota is inferred from token counts,
    /// and no money is computed. Subscription accounts show the usage
    /// overview's own limit metrics; tokens appear only in API mode (or when
    /// the provider's files say the session bills API credits), and for
    /// providers that have no subscription quota at all (owner decision
    /// 2026-10-06).
    private func makeUsagePresentation(
        for row: SessionRowModel,
        now stamp: Date,
        quota quotaFor: (String) -> QuotaReading?
    ) -> SessionUsagePresentation? {
        let providerID =
            row.id.split(separator: "#", maxSplits: 1)
            .first.map(String.init) ?? ""
        let sessionSample = usageSamples[row.id]
        let gate = accountQuotaPolicy(providerID)

        switch usageAccountMode(providerID) {
        case .api:
            return tokenPresentation(sessionSample, row: row, now: stamp)
        case .subscription:
            switch gate {
            case .suppressSubscriptionUseTokens, .signedOut:
                return subscriptionPresentation(nil, providerID: providerID, row: row, now: stamp)
            case .unchecked, .allowSubscription:
                return subscriptionPresentation(
                    quotaFor(providerID), providerID: providerID, row: row, now: stamp)
            }
        case .auto:
            switch gate {
            case .suppressSubscriptionUseTokens:
                // API-billed or explicitly no-subscription-limit account: show
                // session tokens (or rate-limit facts) instead of a dead quota row.
                return tokenPresentation(sessionSample, row: row, now: stamp)
            case .signedOut:
                if let sessionSample, Self.hasTokenOrRateLimitFacts(sessionSample) {
                    return tokenPresentation(sessionSample, row: row, now: stamp)
                }
                return subscriptionPresentation(nil, providerID: providerID, row: row, now: stamp)
            case .unchecked, .allowSubscription:
                break
            }
            let quota = quotaFor(providerID)
            if quota == nil, case .allowSubscription(let observedAfter) = gate,
                observedAfter != nil, let sessionSample,
                Self.hasTokenOrRateLimitFacts(sessionSample)
            {
                return tokenPresentation(sessionSample, row: row, now: stamp)
            }
            switch sessionSample?.derivedAccountMode ?? quota?.derivedAccountMode {
            case .apiCredits:
                return tokenPresentation(sessionSample, row: row, now: stamp)
            case .subscription:
                return subscriptionPresentation(
                    quota, providerID: providerID, row: row, now: stamp)
            case nil:
                // A subscription provider without account evidence still
                // shows its quota, or that none is available; its tokens
                // never stand in for a limit.
                if quota != nil || Self.hasSubscriptionQuota(providerID) {
                    return subscriptionPresentation(
                        quota, providerID: providerID, row: row, now: stamp)
                }
                guard let sessionSample, Self.hasTokenOrRateLimitFacts(sessionSample) else {
                    return nil
                }
                return tokenPresentation(sessionSample, row: row, now: stamp)
            }
        }
    }

    /// Whether the provider's account reports subscription windows (Claude
    /// status line, Codex rollouts).
    static func hasSubscriptionQuota(_ providerID: String) -> Bool {
        switch UsageAccountCatalog.account(forClientProvider: providerID)?.quotaSource {
        case .claudeStatusLine?, .codexRollout?: return true
        default: return false
        }
    }

    private static func hasTokens(_ sample: SessionUsageSample) -> Bool {
        sample.totalsByModel.values.contains { !$0.isEmpty }
    }

    private static func hasTokenOrRateLimitFacts(_ sample: SessionUsageSample) -> Bool {
        hasTokens(sample) || sample.rateLimitedAt != nil
    }

    /// Quota windows with the instant they were observed and the account
    /// evidence that came with them.
    private typealias QuotaReading = (
        windows: [UsageWindow], observedAt: Date, derivedAccountMode: DerivedAccountMode?
    )

    /// Live session samples of one provider that carry quota windows whose
    /// timestamp is not beyond `QuotaClock.futureTolerance`, each with that
    /// timestamp.
    private func quotaSamples(
        providerID: String,
        now stamp: Date
    ) -> [(sample: SessionUsageSample, observedAt: Date)] {
        let keyPrefix = providerID + "#"
        let latestAllowed = stamp.addingTimeInterval(QuotaClock.futureTolerance)
        return usageSamples.compactMap { key, sample in
            guard key.hasPrefix(keyPrefix), !sample.windows.isEmpty,
                let observedAt = sample.quotaObservedAt,
                observedAt <= latestAllowed
            else { return nil }
            return (sample, observedAt)
        }
    }

    /// The newest quota windows for one provider: the newest live session
    /// sample or the account reading the overview holds, whichever was
    /// observed later. Respects `accountQuotaPolicy` so signed-out, switched,
    /// or API-billed accounts never fall back to stale or pre-login samples.
    private func newestQuota(
        providerID: String,
        now stamp: Date
    ) -> QuotaReading? {
        let gate = accountQuotaPolicy(providerID)
        let observedAfter: Date?
        switch gate {
        case .signedOut, .suppressSubscriptionUseTokens:
            return nil
        case .unchecked:
            observedAfter = nil
        case .allowSubscription(let after):
            observedAfter = after
        }
        let latestAllowed = stamp.addingTimeInterval(QuotaClock.futureTolerance)
        let fromSample = quotaSamples(providerID: providerID, now: stamp)
            .filter { entry in
                observedAfter.map { entry.observedAt > $0 } ?? true
            }
            .max { $0.observedAt < $1.observedAt }
            .map { entry -> QuotaReading in
                (
                    windows: entry.sample.windows, observedAt: entry.observedAt,
                    derivedAccountMode: entry.sample.derivedAccountMode
                )
            }
        let fromAccount = accountQuotaWindows(providerID).flatMap { reading -> QuotaReading? in
            guard !reading.windows.isEmpty, reading.observedAt <= latestAllowed,
                observedAfter.map({ reading.observedAt >= $0 }) ?? true
            else { return nil }
            return (
                windows: reading.windows, observedAt: reading.observedAt,
                derivedAccountMode: DerivedAccountMode?.none
            )
        }
        guard let fromAccount else { return fromSample }
        guard let fromSample else { return fromAccount }
        // Ties keep the session sample, which carries account evidence.
        return fromAccount.observedAt > fromSample.observedAt ? fromAccount : fromSample
    }

    /// Account-level view of the freshest provider-owned quota, the Codex
    /// feed of the usage overview: a live sample within
    /// `usageQuotaFreshnessInterval`, otherwise the caller falls back to the
    /// newest rollout file.
    public func freshestQuotaWindows(
        providerID: String, now stamp: Date = Date()
    ) -> (windows: [UsageWindow], observedAt: Date)? {
        guard let sample = freshestQuotaSample(providerID: providerID, now: stamp),
            let observedAt = sample.quotaObservedAt
        else { return nil }
        return (sample.windows, observedAt)
    }

    /// Numbers a provider wrote locally for its live sessions, for the usage
    /// overview: the newest session's totals (never a sum) and the newest
    /// rate-limit mark. Only live sessions are in `usageSamples`. The totals
    /// (and the cost and completeness that belong to them) come from the
    /// newest sample that carries totals, so a rate-limit-only sample, which
    /// is stamped at scan time, never hides them.
    public func liveUsageFacts(providerID: String) -> UsageProviderFacts? {
        let samples = usageSamples.filter { $0.key.hasPrefix(providerID + "#") }.map(\.value)
        let newest =
            samples
            .filter { $0.totalsByModel.values.contains { !$0.isEmpty } }
            .max(by: { $0.observedAt < $1.observedAt })
        let facts = UsageProviderFacts(
            totals: newest?.totalsByModel.values.reduce(UsageTokenTotals(), +) ?? UsageTokenTotals(),
            totalsIncomplete: newest?.totalsIncomplete ?? false,
            costUSD: newest?.providerReportedCostUSD,
            rateLimitedAt: samples.compactMap(\.rateLimitedAt).max())
        return facts.hasContent ? facts : nil
    }

    /// Tokens of the live sessions, of any host client, on models whose id
    /// starts with `modelPrefix`, for a balance account's card (the DeepSeek
    /// balance pays for `deepseek-…` models wherever they run).
    public func liveModelTokens(modelPrefix: String) -> (totals: UsageTokenTotals, incomplete: Bool)? {
        Self.modelTokens(samples: usageSamples, modelPrefix: modelPrefix)
    }

    /// The join behind `liveModelTokens`: model rows matching the prefix
    /// (ignoring case) summed over every sample. Only counters scoped "since
    /// observation start" are summed, because a provider session total holds
    /// history from before AISM looked and would make the card's label wrong.
    /// A sample that dropped model rows marks the sum incomplete.
    nonisolated static func modelTokens(
        samples: [String: SessionUsageSample], modelPrefix: String
    ) -> (totals: UsageTokenTotals, incomplete: Bool)? {
        let prefix = modelPrefix.lowercased()
        guard !prefix.isEmpty else { return nil }
        var totals = UsageTokenTotals()
        var incomplete = false
        for sample in samples.values where sample.scope == .sinceObservationStart {
            for (model, modelTotals) in sample.totalsByModel
            where model.lowercased().hasPrefix(prefix) {
                totals = totals + modelTotals
            }
            if sample.totalsIncomplete { incomplete = true }
        }
        return totals.isEmpty ? nil : (totals, incomplete)
    }

    private func freshestQuotaSample(
        providerID: String,
        now stamp: Date
    ) -> SessionUsageSample? {
        quotaSamples(providerID: providerID, now: stamp)
            .filter { entry in
                stamp.timeIntervalSince(entry.observedAt) <= Self.usageQuotaFreshnessInterval
                    && entry.sample.windows.contains { window in
                        window.resetsAt.map { $0 > stamp } ?? true
                    }
            }
            .max { $0.observedAt < $1.observedAt }?
            .sample
    }

    private func subscriptionPresentation(
        _ quota: QuotaReading?,
        providerID: String,
        row: SessionRowModel,
        now stamp: Date
    ) -> SessionUsagePresentation {
        guard let quota else {
            return SessionUsagePresentation(
                kind: .unavailable,
                contextText: providerAccountContext(row),
                metrics: [
                    SessionUsageMetric(
                        id: "quota-unavailable",
                        label: "Kontingent",
                        value: "nicht verfügbar")
                ],
                // The overview's own note for an account without a value.
                note: UsageAccountCatalog.account(forClientProvider: providerID)
                    .map(UsageOverviewPresenter.noRecentValueNote))
        }
        // The overview's own metrics: same labels, bars, reset lines, stale
        // dimming and the "Unbekannt" rule for a window past its reset.
        let metrics = UsageOverviewPresenter.readingMetrics(
            .windows(quota.windows.sorted { $0.windowMinutes < $1.windowMinutes }),
            observedAt: quota.observedAt, timeZone: timeZone, now: stamp)
        let note =
            metrics.contains(where: \.isStale)
            ? UsageAccountCatalog.account(forClientProvider: providerID)
                .flatMap { UsageOverviewPresenter.staleSubscriptionHint(for: $0.quotaSource) }
            : nil
        return SessionUsagePresentation(
            kind: .subscription,
            contextText: providerAccountContext(row),
            metrics: metrics.map(SessionUsageMetric.init),
            ageText: UsageOverviewPresenter.ageText(
                observedAt: quota.observedAt, now: stamp, timeZone: timeZone),
            note: note)
    }

    /// API mode: this session's exact tokens and rate-limit state, or one honest
    /// row saying the provider reports none. Nothing is estimated.
    private func tokenPresentation(
        _ sample: SessionUsageSample?,
        row: SessionRowModel,
        now stamp: Date
    ) -> SessionUsagePresentation {
        let provider = row.providerName.isEmpty ? "Anbieter" : row.providerName
        let rateLimitMetric = UsageValueFormatter.rateLimitMetric(
            limitedAt: sample?.rateLimitedAt, timeZone: timeZone, now: stamp)
        if let sample, Self.hasTokens(sample) {
            let metrics: [SessionUsageMetric] =
                [rateLimitMetric].compactMap { $0 }
                + [
                    SessionUsageMetric(
                        id: "session-tokens",
                        label: sample.totalsIncomplete ? "Erfasste Tokens" : "Tokens",
                        value: UsageValueFormatter.tokensText(sample.totalsByModel),
                        detail: UsageScopeLabels.scopeText(sample.scope))
                ]
                + [
                    UsageValueFormatter.providerCostMetric(
                        usd: sample.providerReportedCostUSD, providerName: row.providerName)
                ]
                .compactMap { $0 }
            return SessionUsagePresentation(
                kind: .tokens,
                contextText: "\(provider) · diese Session",
                metrics: metrics)
        }
        if let rateLimitMetric {
            return SessionUsagePresentation(
                kind: .tokens,
                contextText: "\(provider) · diese Session",
                metrics: [rateLimitMetric])
        }
        return SessionUsagePresentation(
            kind: .unavailable,
            contextText: "\(provider) · diese Session",
            metrics: [
                SessionUsageMetric(
                    id: "session-tokens",
                    label: "Tokens",
                    value: "von \(provider) nicht gemeldet")
            ])
    }

    private func providerAccountContext(_ row: SessionRowModel) -> String {
        let provider = row.providerName.isEmpty ? "Anbieter" : row.providerName
        return "\(provider)-Konto"
    }

    private func displaySessions() -> [EffectiveSession] {
        displayPipeline.project(
            currentState, mode: rolloutMode, now: now()
        ).sessions
    }

    /// How well the read path is being memoised. Surfaced for diagnostics: a
    /// hit rate that quietly collapses is a performance regression nobody
    /// would otherwise notice.
    public var aggregationCacheHitRate: Double { displayPipeline.cacheHitRate }

    /// Rebuilds the health snapshot from its (filesystem-backed) sources.
    /// `trigger` is a fixed identifier recorded in the integration audit log.
    ///
    /// Throttled, because this parses `~/.claude/settings.json` twice and the
    /// state stream fires it on EVERY state change. With a per-second local
    /// source heartbeat that would be a filesystem storm. User-initiated and
    /// lifecycle-relevant paths pass `force: true`.
    public func refreshHealth(trigger: String = "healthRefresh", force: Bool = false) async {
        guard let healthInputs else { return }
        let stamp = now()
        if !force, let last = lastHealthRefreshAt,
            stamp.timeIntervalSince(last) < Self.healthRefreshInterval,
            stamp >= last
        {
            return
        }
        lastHealthRefreshAt = stamp
        // Repair first, then read: a refresh must report the state after the
        // repair, otherwise the user sees a problem the app already fixed.
        if let notice = healthInputs.repairIntegration(trigger) { lastRepair = notice }

        let persistence = await healthInputs.persistenceHealth()
        let recovery = await healthInputs.persistenceRecovery()
        let (level, detail) = Self.persistenceLevel(persistence)
        let (hooks, missing) = Self.hookHealth(healthInputs.hookStatus())
        let (integration, path) = Self.integrationHealth(healthInputs.integrationStatus())
        let nextHealth = HealthSnapshot(
            persistence: level, persistenceDetail: detail,
            hooks: hooks, missingHookEvents: missing,
            integration: integration, installedRelayPath: path,
            loginStart: healthInputs.loginStartState(),
            lastRepair: lastRepair,
            recovery: recovery?.rawValue)
        if health != nextHealth {
            health = nextHealth
        }
        recomputeEmptyState()
    }

    private func recomputeEmptyState() {
        let kind = EmptyStateProjection.emptyState(
            visibleSessionCount: rows.count,
            hooks: health?.hooks ?? .complete,
            integration: health?.integration ?? .ok,
            persistence: health?.persistence ?? .healthy,
            recovery: health?.recovery != nil)
        if emptyState != kind {
            emptyState = kind
        }
        // The menu bar is built by the display pipeline, which has no health
        // input; stamping the verdict here keeps one source of truth for what
        // counts as "blind" instead of letting two places decide it.
        let dead = kind?.indicatesDeadTracking ?? false
        if statusItem.trackingIsDead != dead {
            statusItem = statusItem.markingTrackingDead(dead)
        }
    }

    /// Scope a Claude-Code-only hook shutdown with current evidence from other
    /// providers. Old, resting or uncertain rows do not prove that a provider
    /// is still reporting now. Current Runtime-API and local-artifact rows may
    /// legitimately be heuristic in the legacy/shadow projection, so the
    /// visible uncertainty state—not exactness alone—is the fail-closed gate.
    public var otherProvidersDeliverEvidence: Bool {
        let claude = AIProviderCatalog.displayName(for: "claude-code")
        return rows.contains { row in
            guard row.providerName != claude,
                row.confidence != .unknown,
                !row.isResting
            else { return false }
            switch row.signalState {
            case .uncertain, .inactive: return false
            case .working, .needsInput, .finished, .idle, .error, .backgroundActive:
                return true
            }
        }
    }

    static func hookHealth(_ status: HookInstaller.HookInstallationStatus)
        -> (HookHealth, missing: [String])
    {
        switch status {
        case .complete: return (.complete, [])
        case .missing: return (.incomplete, HookInstaller.managedHookEvents)
        case .partial(let missing, _): return (.incomplete, missing)
        case .disabledGlobally: return (.disabledGlobally, [])
        case .malformed, .unreadable: return (.unreadable, [])
        }
    }

    static func integrationHealth(_ status: IntegrationStatus)
        -> (IntegrationHealth, path: String?)
    {
        switch status {
        case .matches: return (.ok, nil)
        case .pointsElsewhere(let installed): return (.pointsElsewhere, installed)
        case .brokenTarget(let installed, _): return (.brokenTarget, installed)
        case .notInstalled: return (.notInstalled, nil)
        }
    }

    static func persistenceLevel(_ health: PersistenceHealth)
        -> (PersistenceHealthLevel, detail: String?)
    {
        switch health {
        case .healthy: return (.healthy, nil)
        case .degraded(_, let issue): return (.degraded, issue.rawValue)
        case .unavailable(let issue): return (.unavailable, issue.rawValue)
        }
    }

    private static func makeDiagnostics(inputs: DiagnosticsInputs, now: Date) -> DiagnosticsModel {
        let d = inputs.serverDiagnostics()
        return DiagnosticsModel(
            accessibilityTrusted: inputs.accessibilityTrusted(),
            hooksInstalled: inputs.hooksInstalled(),
            socketPath: inputs.socketPath,
            listening: inputs.listening(),
            acceptedEvents: d.accepted,
            droppedEvents: d.dropped,
            lastEventAt: d.lastEventAt,
            lastSocketError: d.lastError,
            hotkeyStatus: inputs.hotkeyStatus(),
            signing: inputs.signingStatus,
            sourceRevision: inputs.productIdentity.sourceRevision,
            sourceState: inputs.productIdentity.sourceState,
            environment: inputs.productIdentity.environment)
    }
}
