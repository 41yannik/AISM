import Foundation
import Darwin
import DomainCore
import Persistence
import SessionStoreKit
import ServerKit
import RelayKit
import LifecycleKit
import SessionSourceKit

public enum ServerHostError: Error, Equatable {
    case alreadyRunning
    case cannotAcquireLock
    case recoveryPersistFailed(PersistenceIssue)
    case recoveryLoadFailed(PersistenceIssue)
    case socketPathTooLong
}

public enum ShutdownResult: Equatable, Sendable {
    case clean(persistedRevision: UInt64)
    case persistenceFailed(revision: UInt64, issue: PersistenceIssue)
}

/// `@unchecked Sendable` for the same reason `EventSocketServer` is: every
/// mutable member is guarded by `stateLock`, and the rest are either actors,
/// value types or themselves `@unchecked Sendable`.
public final class RunningServer: @unchecked Sendable {
    public let store: SessionStore
    public let server: EventSocketServer
    /// Where the relay parks events while nobody is listening. Exposed so the
    /// periodic pump can drain it again without re-deriving the path.
    public let spool: EventSpool.Config
    /// Lifecycle reconciliation, maintenance, spool draining and the local
    /// session sources, owned here so both composition roots get identical
    /// behaviour instead of two drifting copies.
    public let pumps: HostPumps
    /// Per-scan token-usage samples keyed by storage key. Derived display
    /// data on its own channel: nothing here is persisted, and nothing here
    /// is session truth (ADR-020). The UI is the only intended consumer; a
    /// composition root that shows no board simply never iterates it.
    public let usageStream: AsyncStream<[String: SessionUsageSample]>
    private let stateLock = NSLock()
    private var lockFD: Int32
    private var shutdownTask: Task<ShutdownResult, Never>?

    init(
        store: SessionStore, server: EventSocketServer,
        spool: EventSpool.Config, pumps: HostPumps,
        usageStream: AsyncStream<[String: SessionUsageSample]>, lockFD: Int32
    ) {
        self.store = store
        self.server = server
        self.spool = spool
        self.pumps = pumps
        self.usageStream = usageStream
        self.lockFD = lockFD
    }

    /// Sleep/wake and other AppKit-only signals are forwarded here.
    public func systemEvent(_ input: LifecycleInput) async {
        await lifecycle.systemEvent(input)
        if case .didWake = input { await pumps.scanLocalSourcesNow() }
    }

    private var lifecycle: LifecycleDriver { pumps.lifecycleDriver }

    /// Replays deferred events since the last drain. Cheap when the
    /// spool is absent, which is the normal case.
    @discardableResult
    public func drainSpool() async -> SpoolDrainer.Result {
        await SpoolDrainer.drain(config: spool, apply: { [store] in await store.apply($0) })
    }

    /// Blocking counterpart for AppKit termination and signal paths. It waits
    /// for the same drain task as `shutdownAsync` before releasing the lock.
    @discardableResult
    public func shutdown() -> ShutdownResult {
        let task = beginShutdown()
        let barrier = DispatchSemaphore(value: 0)
        let result = LockedShutdownResult()
        Task.detached {
            result.set(await task.value)
            barrier.signal()
        }
        barrier.wait()
        releaseLock()
        return result.value!
    }

    /// Awaitable, idempotent counterpart to `shutdown()`: drains all
    /// already-enqueued events before releasing the single-instance lock.
    @discardableResult
    public func shutdownAsync() async -> ShutdownResult {
        let result = await beginShutdown().value
        releaseLock()
        return result
    }

    private func beginShutdown() -> Task<ShutdownResult, Never> {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let shutdownTask { return shutdownTask }
        let server = server
        let pumps = pumps
        let store = store
        let spool = spool
        let task = Task.detached { () -> ShutdownResult in
            // Stop ingress first and drain every accepted socket event.
            await server.shutdown()
            // Then prevent periodic/local producers from adding more work and
            // wait for all already-running pump tasks.
            await pumps.stopAndWait()
            await SpoolDrainer.drain(config: spool, apply: { await store.apply($0) })
            switch await store.flush() {
            case .written(let revision),
                .supersededByDeletion(let revision):
                return .clean(persistedRevision: revision)
            case .failed(let revision, let issue):
                return .persistenceFailed(
                    revision: revision, issue: issue)
            }
        }
        shutdownTask = task
        return task
    }

    /// Idempotent: the fd is invalidated after the first release so a second
    /// shutdown path can never double-close a recycled descriptor.
    private func releaseLock() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }
}

private final class LockedShutdownResult: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ShutdownResult?

    func set(_ result: ShutdownResult) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    var value: ShutdownResult? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

public enum ServerHost {

    /// True if a live server currently accepts connections on the socket.
    /// A local unix-domain connect returns immediately.
    public static func isSocketAlive(path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        return result == 0
    }

    /// Single-instance bring-up via an atomic flock on a lock file. A held
    /// lock means another instance owns this state, so we refuse. The lock
    /// is derived from the canonical state path (not the socket path) so
    /// two hosts with different sockets but the same state file are
    /// mutually exclusive. Only the lock holder unlinks the stale socket
    /// and binds — no TOCTOU.
    public static func start(
        socketPath: String,
        stateURL: URL,
        pumps: HostPumpConfiguration = .init(),
        providerHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        sources: [any LocalSessionSource]? = nil
    ) throws -> RunningServer {
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw ServerHostError.socketPathTooLong
        }
        let resolvedSources = sources ?? LocalSourceRegistry.default(home: providerHome)
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        // Ensure the state directory exists (0700) so the lock file can be created.
        let stateDirectory = stateURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: stateDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDirectory.path)
        let canonicalState = URL(fileURLWithPath: stateURL.path).resolvingSymlinksInPath().path
        let lockPath = canonicalState + ".lock"
        let lockFD = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard lockFD >= 0 else { throw ServerHostError.cannotAcquireLock }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw ServerHostError.alreadyRunning
        }

        // Recovery must land on disk before the socket accepts connections:
        // otherwise a concurrent `aism status` read (or a crash right after
        // bring-up) could observe stale-in-memory-but-still-live-on-disk state.
        let fileStore = FileStateStore(fileURL: stateURL)
        let loaded: MonitorState
        var recovery: PersistenceRecovery?
        switch fileStore.loadForWriterChecked() {
        case .none:
            loaded = .empty
        case .loaded(let state):
            loaded = state
        case .loadedRepaired(let state, let dropped, _, let capped):
            loaded = state
            // Only a lost SESSION is a persistence recovery the user must be
            // told about; that report downgrades health. A sanitized model
            // label costs no session and no liveness, so claiming degraded
            // persistence for it would be the alarm the file did not earn.
            // It stays auditable through the pre-repair backup, which
            // `FileStateStore` writes either way and `aism status` names.
            recovery = PersistenceRecovery.forRepair(
                droppedSessionKeys: dropped, cappedSessionKeys: capped)
        case .recoveredEmpty(let reason):
            loaded = .empty
            recovery = reason
        case .failed(let issue):
            flock(lockFD, LOCK_UN)
            close(lockFD)
            throw ServerHostError.recoveryLoadFailed(issue)
        }
        let recoveredAt = Date()
        var recovered = Reducer.clampingFutureEvidence(loaded, to: recoveredAt)
        recovered = Reducer.markingAllLiveStale(recovered, at: recoveredAt)
        recovered = Reducer.purgingClosed(
            recovered,
            before: recoveredAt.addingTimeInterval(-SessionStore.closedRetention))
        do {
            try fileStore.save(recovered)
        } catch PersistenceError.issue(let issue) {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            throw ServerHostError.recoveryPersistFailed(issue)
        }

        let spool = EventSpool.Config.besideSocket(socketPath)
        let auditLogURL = stateDirectory.appendingPathComponent("integration-audit.json")
        let store = SessionStore(
            persistence: fileStore,
            lastKnownGoodWrite: recoveredAt,
            initialRecovery: recovery,
            additionalCleanup: {
                try EventSpool.removeAll(spool)
                try IntegrationAuditLog(url: auditLogURL).removeAll()
            })
        let server = EventSocketServer(
            socketPath: socketPath,
            store: store,
            deferValid: { data in
                EventSpool.append(
                    data,
                    config: spool,
                    deadline: MonotonicDeadline(budget: spool.appendBudget))
            })
        do {
            try server.start()  // unlinks a stale node, binds, chmod 0600
        } catch {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            throw error
        }
        let lifecycle = LifecycleDriver(
            probe: LibprocProcessProbe(),
            tickInterval: pumps.lifecycleInterval,
            snapshot: { SessionSnapshotBuilder.snapshots(from: await store.snapshot()) },
            apply: { await store.apply($0) })
        let (usageStream, usageContinuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self,
            bufferingPolicy: .bufferingNewest(1))
        let localDriver: LocalSourceDriver? =
            pumps.localSourcesEnabled
            ? LocalSourceDriver(
                sources: resolvedSources,
                providerHome: providerHome,
                snapshot: {
                    let state = await store.snapshot()
                    var known = Set<String>()
                    var ended = Set<String>()
                    var identified = Set<String>()
                    for (storageKey, record) in state.sessions {
                        known.insert(storageKey)
                        if case .ended = record.evidence.liveness.assessment {
                            ended.insert(storageKey)
                        }
                        if record.identity.process != nil {
                            identified.insert(storageKey)
                        }
                    }
                    return LocalSourceDriver.Snapshot(
                        known: known, ended: ended, identified: identified)
                },
                apply: { await store.apply($0) },
                publishUsage: { samples in usageContinuation.yield(samples) })
            : nil
        let hostPumps = HostPumps(
            configuration: pumps, lifecycle: lifecycle,
            localSources: localDriver, store: store, spool: spool)

        // Drain overflow left by a previous host or an older relay that
        // buffered events while the host was stopped.
        hostPumps.startInitialSpoolDrain()
        // Reconfirm or demote recovered sessions from real process evidence
        // now, instead of leaving them recovery-stale until the first
        // periodic tick arms one interval from here.
        hostPumps.startInitialLifecycleTick()
        hostPumps.start()
        return RunningServer(
            store: store, server: server, spool: spool,
            pumps: hostPumps, usageStream: usageStream, lockFD: lockFD)
    }
}
