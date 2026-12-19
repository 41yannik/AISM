import Combine
import XCTest
import DomainCore
import Persistence
import SessionStoreKit
import ServerKit
import InstallerKit
import UIModel
import SessionSourceKit
@testable import AppCore

@MainActor
final class AppModelTests: XCTestCase {
    final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        init(initial: MonitorState? = nil) { stored = initial }
        func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        func save(_ state: MonitorState) throws { lock.lock(); defer { lock.unlock() }; stored = state }
    }

    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let base = Date(timeIntervalSince1970: 1000)

    func hookEvent(_ kind: EventKind, at offset: TimeInterval = 0) -> SessionEvent {
        SessionEvent(
            eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
            observedAt: base.addingTimeInterval(offset), receivedAt: base.addingTimeInterval(offset),
            observation: SessionObservation(key: key, cwd: "/tmp/proj-project"), kind: kind)
    }

    func liveRecord(key: SessionKey, cwd: String, activity: ActivityState, at: Date) -> SessionRecordV2 {
        SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: activity, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: AttentionEvidence(state: .seen, source: .hook, observedAt: at),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: cwd, tty: nil, parentPID: nil, processTree: [],
                    lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
    }

    /// Projects a persisted record to its EffectiveSession display form.
    func effective(_ state: MonitorState, _ storageKey: String, now: Date) -> EffectiveSession? {
        state.sessions[storageKey].map { SessionProjector.project($0, now: now) }
    }

    func inputs(_ diagnostics: ServerDiagnostics = ServerDiagnostics()) -> DiagnosticsInputs {
        DiagnosticsInputs(
            socketPath: "/tmp/s.sock", listening: { true },
            serverDiagnostics: { diagnostics }, accessibilityTrusted: { false },
            hooksInstalled: { true }, hotkeyStatus: { .registered })
    }

    func waitUntil(_ cond: @escaping () -> Bool, _ msg: String = "condition") async {
        // State-based poll interval; completion depends on the published model.
        for _ in 0..<400 { if cond() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail(msg)
    }

    func waitUntilStore(
        _ cond: @escaping () async -> Bool,
        _ msg: String = "store condition"
    ) async {
        // State-based poll interval; completion depends on the actor snapshot.
        for _ in 0..<400 { if await cond() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail(msg)
    }

    func testStartPrimesFromRecoveredSnapshot() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let store = SessionStore(persistence: MemoryStore(initial: initial), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        // Recovery downgrades the loaded live session to stale. Badge and panel
        // both present it as uncertain (no more counter/panel asymmetry).
        XCTAssertEqual(model.rows.count, 1)
        XCTAssertEqual(model.rows[0].signalState, .uncertain)
        XCTAssertEqual(model.statusItem.badges.map(\.role), [.uncertain])
        XCTAssertEqual(model.statusItem.badges.first?.count, 1)
        XCTAssertFalse(model.statusItem.showsPlaceholderGlyph)
        model.stop()
    }

    func testDiagnosticsExplainVisibleAndClosedRowsWithoutExportingThem() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        defer { model.stop() }
        func labels() -> [String] {
            model.diagnosticsSections.first { $0.id == "visibility" }?.rows.map(\.label) ?? []
        }
        await store.apply(hookEvent(.userPromptSubmit))
        await waitUntil { model.rows.count == 1 }
        XCTAssertEqual(labels(), ["Claude Code · Sichtbar"])
        await store.apply(hookEvent(.sessionEnd))
        await waitUntil { model.rows.isEmpty }
        XCTAssertEqual(labels(), ["Claude Code · Geschlossen"])
        XCTAssertFalse(model.diagnosticsExportText().contains("Sitzungen im Panel"))
    }

    func testEventPropagatesToProjections() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.userPromptSubmit))
        await waitUntil {
            model.statusItem.badges == [
                StatusBadge(
                    role: .working, count: 1,
                    pulsePeriod: model.statusItem.badges.first?.pulsePeriod, dimmed: false)
            ]
        }
        XCTAssertEqual(model.rows.first?.signalState, .working)
        model.stop()
    }

    func testCurrentEvidenceFromAnotherProviderScopesClaudeHookLoss() async {
        let codexKey = SessionKey(provider: "codex", providerSessionID: "c1")
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .runtimeAPI,
                observedAt: base, receivedAt: base,
                observation: SessionObservation(key: codexKey, cwd: "/tmp/codex-project"),
                kind: .userPromptSubmit))
        await waitUntil { model.rows.first?.providerName == "Codex" }

        XCTAssertEqual(model.rows.first?.providerName, "Codex")
        XCTAssertEqual(model.rows.first?.confidence, .heuristic)
        XCTAssertEqual(model.rows.first?.signalState, .working)
        XCTAssertEqual(model.rows.first?.isResting, false)
        XCTAssertTrue(model.otherProvidersDeliverEvidence)
        let banner = HorizontalPanelLayout.healthBanner(
            sessionCount: model.rows.count,
            emptyState: .hooksDisabledGlobally,
            otherProvidersDeliverEvidence: model.otherProvidersDeliverEvidence)
        XCTAssertEqual(banner?.scope, .providerScopedLoss)
        model.stop()
    }

    func testRecoveredOtherProviderRowDoesNotDowngradeGlobalLoss() async {
        let codexKey = SessionKey(provider: "codex", providerSessionID: "c1")
        var initial = MonitorState.empty
        initial.sessions[codexKey.storageKey] = liveRecord(
            key: codexKey, cwd: "/tmp/codex-project", activity: .working, at: base)
        let store = SessionStore(persistence: MemoryStore(initial: initial), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()

        XCTAssertEqual(model.rows.first?.signalState, .uncertain)
        XCTAssertFalse(model.otherProvidersDeliverEvidence)
        let banner = HorizontalPanelLayout.healthBanner(
            sessionCount: model.rows.count,
            emptyState: .hooksDisabledGlobally,
            otherProvidersDeliverEvidence: model.otherProvidersDeliverEvidence)
        XCTAssertEqual(banner?.scope, .globalTrackingLoss)
        model.stop()
    }

    func testMarkVisibleSeenKeepsFinishedSessionReady() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.userPromptSubmit, at: 0))
        await store.apply(hookEvent(.notification(.agentCompleted), at: 60))
        await waitUntil { model.statusItem.badges.first?.role == .finished }
        model.markAllVisibleSeen()
        await waitUntilStore(
            {
                await self.effective(store.snapshot(), self.key.storageKey, now: self.base)?.attention == .seen
            }, "session was not marked seen")
        XCTAssertEqual(
            model.statusItem.badges.first?.role, .finished,
            "acknowledging a completed task must not hide its ready state")
        model.stop()
    }

    func testMarkSessionSeenMarksOnlyTargetSession() async {
        let key2 = SessionKey(provider: "claude-code", providerSessionID: "s2")
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.stop(windowFocused: false)))
        await store.apply(
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
                observedAt: base, receivedAt: base,
                observation: SessionObservation(key: key2, cwd: "/tmp/other-project"),
                kind: .stop(windowFocused: false)))
        await waitUntil { model.rows.count == 2 }

        model.markSessionSeen(storageKey: key.storageKey)

        await waitUntilStore {
            await self.effective(store.snapshot(), self.key.storageKey, now: self.base)?.attention == .seen
        }
        let snapshot = await store.snapshot()
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.attention, .seen)
        XCTAssertEqual(
            effective(snapshot, key2.storageKey, now: base)?.attention, .unseen,
            "only the clicked session may be marked seen")
        // Invariant: attention only, activity untouched.
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.activity, .turnFinished)
        model.stop()
    }

    func testChildDerivedAggregateCannotNavigateOrAcknowledgeTheRoot() async {
        let childKey = SessionKey(provider: "claude-code", providerSessionID: "child")
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        model.setFusionRolloutMode(.fusion)
        await store.apply(hookEvent(.userPromptSubmit))
        await store.apply(
            SessionEvent(
                eventID: UUID().uuidString,
                schemaVersion: 1,
                source: .hook,
                observedAt: base.addingTimeInterval(1),
                receivedAt: base.addingTimeInterval(1),
                observation: SessionObservation(
                    key: childKey,
                    cwd: "/tmp/proj-project",
                    parentSessionID: key.providerSessionID),
                kind: .stopFailure))
        await waitUntil {
            model.rows.count == 1 && model.rows.first?.isSubagentDerived == true
        }

        XCTAssertFalse(model.canNavigateSession(storageKey: key.storageKey))
        XCTAssertFalse(model.rows[0].canAcknowledge)
        model.markSessionSeen(storageKey: key.storageKey, force: true)
        await model.drainPendingWork()

        let snapshot = await store.snapshot()
        XCTAssertEqual(
            effective(snapshot, childKey.storageKey, now: base.addingTimeInterval(1))?.attention,
            .unseen,
            "a root action must not acknowledge its child-derived warning")
        model.stop()
    }

    /// Navigation feedback offers "Als gesehen markieren" only where the
    /// click would change something; `markSessionSeen` ignores the rest.
    func testCanAcknowledgeOnlyAnUnseenSessionThatIsNotWorking() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.userPromptSubmit))
        await waitUntil { model.rows.count == 1 }
        XCTAssertFalse(
            model.canAcknowledge(storageKey: key.storageKey),
            "a working session has nothing to acknowledge")
        model.offerAcknowledgement(storageKey: key.storageKey)
        XCTAssertNil(model.pendingAcknowledgement)

        await store.apply(hookEvent(.stop(windowFocused: false), at: 1))
        await waitUntil { model.rows.first?.canAcknowledge == true }
        XCTAssertTrue(model.canAcknowledge(storageKey: key.storageKey))
        model.offerAcknowledgement(storageKey: key.storageKey)
        XCTAssertEqual(model.pendingAcknowledgement, key.storageKey)

        XCTAssertFalse(model.canAcknowledge(storageKey: "claude-code#does-not-exist"))
        model.stop()
    }

    func testMarkSessionSeenIgnoresUnknownAndAlreadySeen() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.stop(windowFocused: true)))  // already seen
        await waitUntil { model.rows.count == 1 }
        model.markSessionSeen(storageKey: "claude-code#does-not-exist")
        model.markSessionSeen(storageKey: key.storageKey)
        await model.drainPendingWork()
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.attention, .seen)
        model.stop()
    }

    func testConsecutiveUserActionsReachTheStoreInOrder() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.stop(windowFocused: false)))
        await waitUntil { model.rows.count == 1 }

        model.markSessionSeen(storageKey: key.storageKey)
        model.markSessionSeen(storageKey: key.storageKey, force: true)
        await model.drainPendingWork()

        let snapshot = await store.snapshot()
        XCTAssertEqual(effective(snapshot, key.storageKey, now: base)?.attention, .seen)
        model.stop()
    }

    func testMarkAllVisibleSeenMarksAllUnseenFinished() async {
        let key2 = SessionKey(provider: "claude-code", providerSessionID: "s2")
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.stop(windowFocused: false)))
        await store.apply(
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
                observedAt: base, receivedAt: base,
                observation: SessionObservation(key: key2, cwd: "/tmp/other-project"),
                kind: .stop(windowFocused: false)))
        await waitUntil { model.rows.count == 2 }

        model.markAllVisibleSeen()

        await waitUntilStore {
            await store.snapshot().effectiveSessions(now: self.base).allSatisfy { $0.attention == .seen }
        }
        model.stop()
    }

    func healthInputs(
        persistence: PersistenceHealth = .healthy(lastSuccessfulWrite: Date(timeIntervalSince1970: 500)),
        recovery: PersistenceRecovery? = nil,
        hookStatus: HookInstaller.HookInstallationStatus = .complete,
        integration: IntegrationStatus = .matches,
        loginStart: LoginStartState = .disabled,
        repairIntegration: @escaping (String) -> RepairNotice? = { _ in nil }
    ) -> HealthInputs {
        HealthInputs(
            persistenceHealth: { persistence },
            persistenceRecovery: { recovery },
            hookStatus: { hookStatus },
            integrationStatus: { integration },
            loginStartState: { loginStart },
            repairIntegration: repairIntegration)
    }

    /// An unattended write to a file the app does not own must stay visible,
    /// including after the integration itself is healthy again.
    func testAutomaticRepairIsRecordedAndStaysVisible() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let triggers = TriggerRecorder()
        let notice = RepairNotice(
            at: base, repaired: true, reason: nil,
            backupFileName: "settings.backup-42.json")
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: healthInputs(repairIntegration: { trigger in
                triggers.record(trigger)
                return triggers.count == 1 ? notice : nil
            }),
            now: { self.base })

        await model.refreshHealth(trigger: "launch")
        XCTAssertEqual(try XCTUnwrap(model.health).lastRepair, notice)
        XCTAssertEqual(triggers.all, ["launch"])

        // Second refresh repairs nothing, but the notice must not disappear.
        // Forced, because the throttle would otherwise coalesce it into the first.
        await model.refreshHealth(trigger: "healthRefresh", force: true)
        XCTAssertEqual(try XCTUnwrap(model.health).lastRepair, notice)
        XCTAssertEqual(triggers.all, ["launch", "healthRefresh"])
    }

    /// Repair must run BEFORE the status is read, otherwise health shows a
    /// problem the app already fixed.
    func testRepairRunsBeforeIntegrationStatusIsRead() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let order = TriggerRecorder()
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: HealthInputs(
                persistenceHealth: { .healthy(lastSuccessfulWrite: self.base) },
                persistenceRecovery: { nil },
                hookStatus: {
                    order.record("hookStatus"); return .complete
                },
                integrationStatus: {
                    order.record("integrationStatus"); return .matches
                },
                loginStartState: { .disabled },
                repairIntegration: { _ in
                    order.record("repair")
                    return RepairNotice(
                        at: self.base, repaired: true, reason: nil,
                        backupFileName: nil)
                }),
            now: { self.base })

        await model.refreshHealth(trigger: "launch")
        XCTAssertEqual(order.all.first, "repair")
    }

    /// The state stream calls refreshHealth on EVERY state change, and each
    /// call parses settings.json twice. With a per-second heartbeat that would
    /// be a filesystem storm.
    func testHealthRefreshIsThrottled() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let calls = TriggerRecorder()
        var clock = base
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: HealthInputs(
                persistenceHealth: { .healthy(lastSuccessfulWrite: self.base) },
                persistenceRecovery: { nil },
                hookStatus: {
                    calls.record("hookStatus"); return .complete
                },
                integrationStatus: { .matches },
                loginStartState: { .disabled }),
            now: { clock })

        for _ in 0..<50 { await model.refreshHealth() }
        XCTAssertEqual(calls.count, 1, "unforced refreshes inside the window must coalesce")

        clock = base.addingTimeInterval(AppModel.healthRefreshInterval + 1)
        await model.refreshHealth()
        XCTAssertEqual(calls.count, 2, "after the window a refresh happens again")
    }

    func testForcedRefreshBypassesTheThrottle() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let calls = TriggerRecorder()
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: HealthInputs(
                persistenceHealth: { .healthy(lastSuccessfulWrite: self.base) },
                persistenceRecovery: { nil },
                hookStatus: {
                    calls.record("hookStatus"); return .complete
                },
                integrationStatus: { .matches },
                loginStartState: { .disabled }),
            now: { self.base })

        await model.refreshHealth()
        await model.refreshHealth(force: true)
        await model.refreshHealth(force: true)
        XCTAssertEqual(calls.count, 3)
    }

    final class TriggerRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func record(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
        var count: Int { all.count }
    }

    func testHistoricalRecoveryStaysVisibleWithoutDegradingCurrentHealth() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store,
            diagnostics: inputs(),
            health: healthInputs(recovery: .corruptStateQuarantined),
            now: { self.base })

        await model.refreshHealth()

        let health = try XCTUnwrap(model.health)
        XCTAssertEqual(health.persistence, .healthy)
        XCTAssertNil(health.persistenceDetail)
        XCTAssertEqual(health.recovery, "corruptStateQuarantined")
        XCTAssertEqual(model.emptyState, .stateRecovered)
        XCTAssertFalse(model.statusItem.trackingIsDead)
    }

    /// The repair path reaches the same surface as a full quarantine: a
    /// session-dropping repair is not silently swallowed just because the
    /// store still holds real data.
    func testInvalidSessionsDroppedIsVisibleAsRecovery() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store,
            diagnostics: inputs(),
            health: healthInputs(recovery: .invalidSessionsDropped),
            now: { self.base })

        await model.refreshHealth()

        let health = try XCTUnwrap(model.health)
        XCTAssertEqual(health.persistence, .healthy)
        XCTAssertNil(health.persistenceDetail)
        XCTAssertEqual(health.recovery, "invalidSessionsDropped")
        XCTAssertEqual(model.emptyState, .stateRecovered)
    }

    func testRefreshHealthBuildsSnapshot() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: healthInputs(
                persistence: .degraded(lastSuccessfulWrite: nil, issue: .diskFull),
                hookStatus: .partial(missing: ["Stop"], conflicting: []),
                integration: .pointsElsewhere(installed: "/old/aism relay"),
                loginStart: .requiresApproval),
            now: { self.base })
        await model.refreshHealth()
        let health = try XCTUnwrap(model.health)
        XCTAssertEqual(health.persistence, .degraded)
        XCTAssertEqual(health.persistenceDetail, "diskFull")
        XCTAssertEqual(health.hooks, .incomplete)
        XCTAssertEqual(health.missingHookEvents, ["Stop"])
        XCTAssertEqual(health.integration, .pointsElsewhere)
        XCTAssertEqual(health.installedRelayPath, "/old/aism relay")
        XCTAssertEqual(health.loginStart, .requiresApproval)
    }

    func testEmptyStateDefaultsToNoSessionsBeforeHealthRefresh() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: healthInputs(), now: { self.base })
        await model.start()
        XCTAssertEqual(model.emptyState, .noSessions)
        model.stop()
    }

    func testEmptyStateReflectsRefreshedHealth() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: healthInputs(hookStatus: .missing, integration: .notInstalled),
            now: { self.base })
        await model.start()
        await model.refreshHealth()
        XCTAssertEqual(model.emptyState, .hooksMissing)
        model.stop()
    }

    func testEmptyStateNilWhileSessionsVisible() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(
            store: store, diagnostics: inputs(),
            health: healthInputs(hookStatus: .missing, integration: .notInstalled),
            now: { self.base })
        await model.start()
        await model.refreshHealth()
        await store.apply(hookEvent(.userPromptSubmit))
        await waitUntil { model.rows.count == 1 }
        XCTAssertNil(model.emptyState)
        model.stop()
    }

    func testMapperTables() {
        XCTAssertEqual(AppModel.hookHealth(.complete).0, HookHealth.complete)
        XCTAssertEqual(AppModel.hookHealth(.missing).0, HookHealth.incomplete)
        XCTAssertEqual(AppModel.hookHealth(.missing).missing, HookInstaller.managedHookEvents)
        XCTAssertEqual(AppModel.hookHealth(.partial(missing: ["Stop"], conflicting: [])).missing, ["Stop"])
        XCTAssertEqual(AppModel.hookHealth(.disabledGlobally).0, HookHealth.disabledGlobally)
        XCTAssertEqual(AppModel.hookHealth(.unreadable).0, HookHealth.unreadable)
        XCTAssertEqual(AppModel.hookHealth(.malformed).0, HookHealth.unreadable)

        XCTAssertEqual(AppModel.integrationHealth(.matches).0, IntegrationHealth.ok)
        XCTAssertEqual(AppModel.integrationHealth(.pointsElsewhere(installed: "/x relay")).path, "/x relay")
        XCTAssertEqual(AppModel.integrationHealth(.notInstalled).0, IntegrationHealth.notInstalled)

        XCTAssertEqual(
            AppModel.persistenceLevel(.healthy(lastSuccessfulWrite: .distantPast)).0,
            PersistenceHealthLevel.healthy)
        XCTAssertEqual(
            AppModel.persistenceLevel(.degraded(lastSuccessfulWrite: nil, issue: .diskFull)).detail,
            "diskFull")
        XCTAssertEqual(
            AppModel.persistenceLevel(.unavailable(issue: .permissionDenied)).0,
            PersistenceHealthLevel.unavailable)
    }

    func testFusionDiagnosticsAggregateAcrossSessions() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        // Hook working, then an immediate AX override attempt: suppressed once.
        await store.apply(hookEvent(.userPromptSubmit))
        await store.apply(
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .ax,
                observedAt: base.addingTimeInterval(1), receivedAt: base.addingTimeInterval(1),
                observation: SessionObservation(key: key), kind: .stop(windowFocused: false)))
        // These counters are recomputed on the projection tick, not per event:
        // each shadow sample runs both projections for every record, which is
        // far too much work to spend on every arriving event for two numbers
        // nothing reads between ticks. So gate on the event being ingested,
        // then take the tick the app itself would take.
        // The suppression is invisible in the rows by design, so there is
        // nothing else to gate on: tick, then look, until it shows up.
        await waitUntilStore {
            model.refresh()
            return model.fusion.suppressedOverrides == 1
        }
        XCTAssertEqual(model.fusion.suppressedOverrides, 1)
        model.stop()
    }

    func testDiagnosticsReflectInputs() async {
        var diag = ServerDiagnostics()
        diag.accepted = 5
        diag.dropped = 2
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(diag), now: { self.base })
        await model.start()
        XCTAssertEqual(model.diagnostics.acceptedEvents, 5)
        XCTAssertEqual(model.diagnostics.droppedEvents, 2)
        XCTAssertTrue(model.diagnostics.hooksInstalled)
        XCTAssertFalse(model.diagnostics.accessibilityTrusted)
        model.stop()
    }

    func testClearSessionDataUpdatesPublishedRows() async {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: inputs(), now: { self.base })
        await model.start()
        await store.apply(hookEvent(.userPromptSubmit))
        await waitUntil { model.rows.count == 1 }

        let deleted = await model.clearSessionData()
        XCTAssertTrue(deleted)
        await waitUntil { model.rows.isEmpty }
        XCTAssertEqual(model.emptyState, .noSessions)
        model.stop()
    }
}

extension AppModelTests {

    /// The signing status reaches the diagnostics view. It travels through a
    /// defaulted parameter, which keeps old call sites compiling and would
    /// otherwise hide a forgotten wiring in AppDelegate.
    func testSigningStatusReachesDiagnostics() {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        var wired = DiagnosticsInputs(
            socketPath: "/tmp/s.sock", listening: { true },
            serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
            hooksInstalled: { true }, hotkeyStatus: { .registered })
        wired.signingStatus = .locallySigned
        let model = AppModel(store: store, diagnostics: wired, now: { self.base })
        XCTAssertEqual(model.diagnostics.signing, .locallySigned)
    }

    // MARK: The way back after a jump

    func testTheReturnOfferIsShownAndCanBeTaken() {
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: inputs(), now: { self.base })

        model.offerReturn(to: "Safari")
        XCTAssertEqual(model.pendingReturn, "Safari")

        model.clearReturn()
        XCTAssertNil(model.pendingReturn)
    }

    /// A second jump must not have its offer removed by the FIRST jump's
    /// expiry, and a taken offer must not come back when the older timer runs
    /// out. Both are the same bug and the generation counter is what prevents it.
    func testANewerOfferSurvivesTheOlderOnesExpiry() {
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: inputs(), now: { self.base })

        model.offerReturn(to: "Safari")
        model.offerReturn(to: "Terminal")
        XCTAssertEqual(model.pendingReturn, "Terminal")

        model.clearReturn()
        model.offerReturn(to: "Finder")
        XCTAssertEqual(model.pendingReturn, "Finder")
    }
}

// MARK: Provider configuration is read from disk, not on the display timer

extension AppModelTests {

    func testProviderChannelBecomesObservedOnlyAfterMatchingLedgerEvidence() async throws {
        var wired = inputs()
        wired.providerIntegrations = {
            [
                ProviderIntegrationResult(
                    provider: "codex",
                    state: .degraded,
                    channels: [
                        ProviderChannelHealth(
                            channel: .hooks, state: .configuredUnverified),
                        ProviderChannelHealth(
                            channel: .otel, state: .configuredUnverified),
                    ])
            ]
        }
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let model = AppModel(store: store, diagnostics: wired, now: { self.base })
        await model.start()
        XCTAssertEqual(
            model.providerIntegrations[0].channels[0].state,
            .configuredUnverified)

        let codexKey = SessionKey(provider: "codex", providerSessionID: "thread-1")
        await store.apply(
            SessionEvent(
                eventID: "codex-hook-observed",
                schemaVersion: 1,
                source: .hook,
                observedAt: base,
                receivedAt: base,
                observation: SessionObservation(key: codexKey, cwd: "/tmp/project"),
                kind: .userPromptSubmit))
        await waitUntil {
            model.providerIntegrations.first?.channels.first?.state == .observed
        }

        let channels = try XCTUnwrap(model.providerIntegrations.first?.channels)
        XCTAssertEqual(channels[0].state, .observed)
        XCTAssertEqual(channels[0].evidenceCount, 2)
        XCTAssertEqual(channels[0].lastObservedAt, base)
        XCTAssertEqual(channels[1].state, .configuredUnverified)
        model.stop()
    }

    /// Sampling the running app found this on the one-second panel timer,
    /// where it was 76 % of the timer's cost: four provider config files
    /// parsed every second for values that change when the user installs
    /// something.
    func testProviderConfigurationIsNotReReadOnEveryRefresh() {
        final class Counter: @unchecked Sendable { var reads = 0 }
        let counter = Counter()
        var wired = inputs()
        wired.providerIntegrations = {
            counter.reads += 1
            return [ProviderIntegrationResult(provider: "claude-code", state: .configured)]
        }
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: wired, now: { self.base })

        for _ in 0..<10 { model.refresh() }

        XCTAssertEqual(counter.reads, 1, "one read serves the whole TTL window")
        XCTAssertEqual(model.providerIntegrations.count, 1)
    }

    /// The cache must expire, or an install would never show up.
    func testProviderConfigurationIsReReadAfterTheTTL() {
        final class Counter: @unchecked Sendable { var reads = 0 }
        let counter = Counter()
        var wired = inputs()
        wired.providerIntegrations = {
            counter.reads += 1
            return [ProviderIntegrationResult(provider: "claude-code", state: .configured)]
        }
        var stamp = base
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: wired, now: { stamp })

        model.refresh()
        stamp = base.addingTimeInterval(AppModel.providerConfigurationTTL + 1)
        model.refresh()

        XCTAssertEqual(counter.reads, 2)
    }

    /// And an explicit trigger must not wait for it: a repair or a version
    /// change has to be visible immediately.
    func testForcedRefreshReReadsImmediately() {
        final class Counter: @unchecked Sendable { var reads = 0 }
        let counter = Counter()
        var wired = inputs()
        wired.providerIntegrations = {
            counter.reads += 1
            return []
        }
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: wired, now: { self.base })

        model.refresh()
        model.refreshProviderIntegrations()

        XCTAssertEqual(counter.reads, 2)
    }

    func usageSample(
        input: Int,
        derived: DerivedAccountMode? = nil,
        incomplete: Bool = false,
        modelID: String = "claude-sonnet-5",
        windows: [UsageWindow] = [],
        quotaObservedAt: Date? = nil,
        observedAt: Date? = nil
    ) -> SessionUsageSample {
        SessionUsageSample(
            totalsByModel: [modelID: UsageTokenTotals(inputTokens: input)],
            scope: .sinceObservationStart,
            derivedAccountMode: derived,
            windows: windows,
            totalsIncomplete: incomplete,
            quotaObservedAt: quotaObservedAt
                ?? (windows.isEmpty ? nil : (observedAt ?? base)),
            observedAt: observedAt ?? base)
    }

    func testUsageJoinShowsTokensInAPIMode() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base },
            usageStream: stream,
            usageAccountMode: { _ in .api })
        await model.start()
        continuation.yield([key.storageKey: usageSample(input: 1_000_000)])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens }, "API mode shows tokens")
        XCTAssertEqual(
            model.rows.first?.usage?.kind, .tokens,
            "no money is computed anywhere: API sessions show tokens")
        XCTAssertEqual(model.rows.first?.usage?.metrics.first?.label, "Tokens")
        XCTAssertEqual(model.rows.first?.usage?.metrics.first?.value, "1.0M in · 0 out")
        model.stop()
        continuation.finish()
    }

    func testAutoWithoutAccountEvidenceShowsQuotaRowNotTokensForSubscriptionProvider() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base },
            usageStream: stream,
            usageAccountMode: { _ in .auto })
        await model.start()
        continuation.yield([key.storageKey: usageSample(input: 1_000_000)])
        await waitUntil(
            { model.liveUsageFacts(providerID: "claude-code") != nil },
            "the token sample has landed")
        // Claude is a subscription provider: without account evidence and
        // without a quota it says so, and its tokens never stand in.
        XCTAssertEqual(model.rows.first?.usage?.kind, .unavailable)
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.label), ["Kontingent"])
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["nicht verfügbar"])
        XCTAssertEqual(
            model.rows.first?.usage?.note,
            "Gerade kein aktueller Wert. Noch kein Limit von Claude. „Aktualisieren“ in der Nutzungsübersicht fragt Claude.",
            "the overview's note for an account without a value")
        model.stop()
        continuation.finish()
    }

    func testUsageJoinShowsTokensWhenAutoDerivesAPICredits() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base },
            usageStream: stream,
            usageAccountMode: { _ in .auto })
        await model.start()
        continuation.yield([
            key.storageKey: usageSample(
                input: 1_000_000, derived: .apiCredits)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens }, "auto + apiCredits shows tokens")
        XCTAssertEqual(model.rows.first?.usage?.kind, .tokens)
        XCTAssertEqual(model.rows.first?.usage?.metrics.first?.value, "1.0M in · 0 out")
        model.stop()
        continuation.finish()
    }

    func testUsageSnapshotReplaceDropsGoneSessions() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base },
            usageStream: stream, usageAccountMode: { _ in .api })
        await model.start()
        continuation.yield([key.storageKey: usageSample(input: 10)])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens }, "usage should appear")
        continuation.yield([:])
        // The session's tokens leave with its key; API mode then says the
        // provider reports none.
        await waitUntil(
            { model.rows.first?.usage?.kind == .unavailable },
            "gone keys must leave the card")
        model.stop()
        continuation.finish()
    }

    func testIncompleteTotalsAreLabelledAsPartial() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base },
            usageStream: stream,
            usageAccountMode: { _ in .api })
        await model.start()
        continuation.yield([
            key.storageKey: usageSample(
                input: 1_000_000, incomplete: true)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens }, "tokens still show")
        XCTAssertEqual(model.rows.first?.usage?.kind, .tokens)
        XCTAssertEqual(
            model.rows.first?.usage?.metrics.first?.label, "Erfasste Tokens",
            "a truncated model map is labelled as partial")
        model.stop()
        continuation.finish()
    }

    func testFreshSubscriptionWindowsShowRemainingQuotaInHoverRow() async throws {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base }, usageStream: stream)
        await model.start()
        let short = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 27, windowMinutes: 300,
                resetsAt: base.addingTimeInterval(600)))
        let week = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 58.5, windowMinutes: 10_080,
                resetsAt: base.addingTimeInterval(1_000)))

        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [week, short])
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .subscription })

        XCTAssertEqual(
            model.rows.first?.usage?.metrics.map(\.label),
            ["5-Stunden-Limit", "Wochenlimit"], "the usage overview's labels")
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.isStale), [false, false])
        XCTAssertNil(model.rows.first?.usage?.ageText, "a live value needs no Stand line")
        XCTAssertNil(model.rows.first?.usage?.note)
        XCTAssertEqual(
            model.rows.first?.usage?.metrics.map(\.value),
            ["73 % übrig", "41,5 % übrig"])
        XCTAssertEqual(
            model.rows.first?.usage?.metrics.map(\.remainingFraction),
            [0.73, 0.415])
        XCTAssertTrue(model.board.rows.count == 1)
        XCTAssertFalse(Mirror(reflecting: model.board).children.contains { $0.label == "usage" })
        model.stop()
        continuation.finish()
    }

    func testStaleSubscriptionQuotaStaysVisibleDimmedWithoutTokens() async throws {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base }, usageStream: stream,
            timeZone: try XCTUnwrap(TimeZone(identifier: "UTC")))
        await model.start()
        let quota = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300,
                resetsAt: base.addingTimeInterval(600)))

        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [quota],
                quotaObservedAt: base.addingTimeInterval(
                    -UsageOverviewPresenter.staleAfter - 1),
                observedAt: base)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .subscription })

        let usage = try XCTUnwrap(model.rows.first?.usage)
        XCTAssertEqual(usage.kind, .subscription, "old quota is shown, never dropped")
        XCTAssertEqual(usage.metrics.map(\.label), ["5-Stunden-Limit"])
        XCTAssertEqual(usage.metrics.map(\.value), ["90 % übrig"])
        XCTAssertEqual(usage.metrics.map(\.isStale), [true], "stale reads dimmed")
        XCTAssertEqual(usage.metrics.map(\.remainingFraction), [0.9])
        XCTAssertFalse(
            usage.metrics.contains { $0.label.contains("Tokens") },
            "no token row for a subscription provider")
        XCTAssertEqual(usage.ageText, "Stand: heute 00:01")
        XCTAssertEqual(
            usage.note,
            UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
        model.stop()
        continuation.finish()
    }

    func testBurstOfStateAndUsageUpdatesCoalescesIntoMinimalDisplayProjections() async throws {
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let (usageStream, usageContinuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: store,
            diagnostics: inputs(),
            now: { self.base },
            usageStream: usageStream,
            usageAccountMode: { _ in .api },
            displayCoalesceInterval: 0.08)
        await model.start()
        XCTAssertEqual(model.displayProjectionCount, 1)

        // Rapid burst of 20 state updates + 5 usage updates inside one window.
        await store.apply(hookEvent(.userPromptSubmit, at: 0))
        for index in 1..<19 {
            await store.apply(hookEvent(.toolCompleted, at: TimeInterval(index)))
        }
        await store.apply(hookEvent(.stop(windowFocused: false), at: 19))
        for step in 1...5 {
            usageContinuation.yield([
                key.storageKey: usageSample(
                    input: step * 100,
                    observedAt: base.addingTimeInterval(TimeInterval(step)))
            ])
        }

        await waitUntil {
            model.rows.first?.signalState == .finished
                && model.liveUsageFacts(providerID: "claude-code")?.totals.inputTokens == 500
        }

        XCTAssertLessThanOrEqual(
            model.displayProjectionCount, 3,
            "20 state events + 5 usage snapshots should coalesce instead of projecting per event")
        XCTAssertEqual(model.rows.first?.signalState, .finished)
        XCTAssertEqual(model.liveUsageFacts(providerID: "claude-code")?.totals.inputTokens, 500)
        model.stop()
        usageContinuation.finish()
    }

    func testRedundantRefreshDoesNotEmitObjectWillChange() async {
        var initial = MonitorState.empty
        initial.sessions[key.storageKey] = liveRecord(
            key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        let store = SessionStore(persistence: MemoryStore(initial: initial), now: { self.base })
        let model = AppModel(
            store: store,
            diagnostics: inputs(),
            now: { self.base },
            displayCoalesceInterval: 0)
        await model.start()
        model.refresh()

        var changeCount = 0
        let cancellable = model.objectWillChange.sink { _ in
            changeCount += 1
        }
        for _ in 0..<10 {
            model.refresh()
        }
        cancellable.cancel()

        XCTAssertEqual(
            changeCount, 0,
            "repeating refresh with unchanged state must not trigger redundant UI re-renders")
        model.stop()
    }

    func testNonFiniteOrOverflowingDisplayCoalesceIntervalsDoNotTrap() async {
        for interval in [TimeInterval.nan, .infinity, -.infinity, -5.0, .greatestFiniteMagnitude] {
            let store = SessionStore(
                persistence: MemoryStore(initial: .empty),
                flushInterval: 0,
                now: { self.base })
            let model = AppModel(
                store: store,
                diagnostics: inputs(),
                now: { self.base },
                displayCoalesceInterval: interval)
            await model.start()
            await store.apply(
                SessionEvent(
                    eventID: "evt-interval-\(interval)",
                    schemaVersion: 2,
                    source: .hook,
                    observedAt: base,
                    receivedAt: base,
                    observation: SessionObservation(key: key, cwd: "/tmp/proj-project"),
                    kind: .userPromptSubmit))
            await waitUntil(
                {
                    model.refresh()
                    return model.rows.count == 1
                },
                "expected projected row for displayCoalesceInterval=\(interval)")
            XCTAssertEqual(model.rows.count, 1)
            model.stop()
        }
    }
}
