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
        await emit(queue.sync { coordinator.handle(.reconciliationTick, sessions: sessions, now: now) })
        for session in sessions {
            guard let identity = session.processIdentity else { continue }
            if case .ended = session.assessment { continue }
            let alive = probe.isAlive(identity)
            let events = queue.sync {
                coordinator.handle(
                    .processCheckResult(key: session.key, alive: alive),
                    sessions: sessions, now: now)
            }
            await emit(events)
        }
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
                processIdentity: record.identity.process)
        }
    }
}
