import Foundation
import DomainCore

/// Thin composition shared by the app host and `aism serve`: pulls a session
/// snapshot, runs process checks, feeds the pure coordinator, applies its
/// events. Detects wake-by-time-jump for hosts without NSWorkspace.
public final class LifecycleDriver: @unchecked Sendable {
    private var coordinator: LifecycleCoordinator
    private let probe: any ProcessProbing
    private let snapshot: () async -> [SessionSnapshot]
    private let apply: (SessionEvent) async -> Void
    private let tickInterval: TimeInterval
    private var lastTickAt: Date?
    private let queue = DispatchQueue(label: "aism.lifecycle-driver")

    public init(
        policy: ProjectionPolicy = ProjectionPolicy(),
        probe: any ProcessProbing,
        tickInterval: TimeInterval = 30,
        snapshot: @escaping () async -> [SessionSnapshot],
        apply: @escaping (SessionEvent) async -> Void
    ) {
        self.coordinator = LifecycleCoordinator(policy: policy)
        self.probe = probe
        self.tickInterval = tickInterval
        self.snapshot = snapshot
        self.apply = apply
    }

    public func systemEvent(_ input: LifecycleInput, now: Date = Date()) async {
        let sessions = await snapshot()
        await emit(queue.sync { coordinator.handle(input, sessions: sessions, now: now) })
    }

    public func tick(now: Date = Date()) async {
        // A tick gap far beyond the interval means the machine slept without
        // us seeing a wake notification (plain `aism serve`).
        let gapWake: Bool = queue.sync {
            defer { lastTickAt = now }
            guard let last = lastTickAt else { return false }
            return now.timeIntervalSince(last) > 2 * tickInterval
        }
        if gapWake { await systemEvent(.didWake, now: now) }

        let sessions = await snapshot()
        // An expired suspicion is provisional until this tick checks the
        // process. A confirmed recovery must win even at the exact deadline.
        let pending = queue.sync { coordinator.handle(.reconciliationTick, sessions: sessions, now: now) }
        var recovered = Set<SessionKey>()
        for session in sessions {
            guard let identity = session.processIdentity else { continue }
            if case .ended = session.assessment { continue }
            let result = probe.result(for: identity)
            if !pending.isEmpty, result == .alive { recovered.insert(session.key) }
            let input: LifecycleInput
            if result == .gone, session.hasExactAntigravityProcessBinding {
                input = .confirmedProcessExit(key: session.key)
            } else {
                input = .processCheckResult(key: session.key, alive: result == .alive)
            }
            let events = queue.sync {
                coordinator.handle(input, sessions: sessions, now: now)
            }
            await emit(events)
        }
        guard !pending.isEmpty else { return }
        // The probe or a concurrent provider event may have replaced the
        // process generation or the stale interval while we awaited apply.
        let latest = Dictionary(uniqueKeysWithValues: await snapshot().map { ($0.key, $0) })
        let original = Dictionary(uniqueKeysWithValues: sessions.map { ($0.key, $0) })
        await emit(
            pending.filter {
                let key = $0.observation.key
                guard !recovered.contains(key), let before = original[key], let after = latest[key]
                else { return false }
                // A stronger confirmation of the same loss keeps its original deadline.
                return before.processIdentity == after.processIdentity && before.assessment == after.assessment
            })
    }

    private func emit(_ events: [SessionEvent]) async {
        for event in events { await apply(event) }
    }
}

/// Maps persisted session records to the lightweight snapshots the driver
/// needs, shared by the AppKit glue and `aism serve`.
public enum SessionSnapshotBuilder {
    public static func snapshots(from state: MonitorState) -> [SessionSnapshot] {
        state.sessions.values.map { record in
            SessionSnapshot(
                key: record.identity.key,
                assessment: record.evidence.liveness.assessment,
                processIdentity: record.identity.process,
                hasExactAntigravityProcessBinding: record.hasExactAntigravityProcessBinding,
                hasConfirmedProcessLoss: record.hasConfirmedProcessLoss)
        }
    }
}
