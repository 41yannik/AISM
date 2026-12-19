import Dispatch
import Foundation
import DomainCore
import LifecycleKit
import RelayKit
import SessionSourceKit
import SessionStoreKit

public struct HostPumpConfiguration: Sendable {
    public var lifecycleInterval: TimeInterval
    public var maintenanceInterval: TimeInterval
    public var spoolDrainInterval: TimeInterval
    /// Fast tier: how often a recent change may trigger a scan.
    public var localSourceMinimumInterval: TimeInterval
    /// Slow tier, used while sessions exist but nothing has changed recently.
    /// Must stay comfortably under `ProjectionPolicy.localStoreConfidenceDecay`
    /// (90 s), otherwise a working session decays between two scans.
    public var localSourceSlowInterval: TimeInterval
    /// How long after the last change the fast tier drops to the slow one.
    public var localSourceIdleThreshold: TimeInterval
    public var localSourcesEnabled: Bool

    public init(
        lifecycleInterval: TimeInterval = 30,
        maintenanceInterval: TimeInterval = 30 * 60,
        spoolDrainInterval: TimeInterval = 60,
        localSourceMinimumInterval: TimeInterval = 1,
        localSourceSlowInterval: TimeInterval = 15,
        localSourceIdleThreshold: TimeInterval = 20,
        localSourcesEnabled: Bool = true
    ) {
        self.lifecycleInterval = lifecycleInterval
        self.maintenanceInterval = maintenanceInterval
        self.spoolDrainInterval = spoolDrainInterval
        self.localSourceMinimumInterval = localSourceMinimumInterval
        self.localSourceSlowInterval = localSourceSlowInterval
        self.localSourceIdleThreshold = localSourceIdleThreshold
        self.localSourcesEnabled = localSourcesEnabled
    }

    public static let disabled = HostPumpConfiguration(localSourcesEnabled: false)
}

/// Every periodic job the host needs, owned in one place.
///
/// Previously the app and `aism serve` each built their own LifecycleDriver
/// and their own timer, with different cadences and different maintenance
/// behaviour. Anything added later would have had to be added twice, and the
/// local-source pump is exactly such a thing.
public final class HostPumps: @unchecked Sendable {

    private let queue = DispatchQueue(label: "aism.host-pumps", qos: .utility)
    private let lock = NSLock()
    /// Separate from `lock`: drain results are recorded from the drain tasks,
    /// which must not contend with the watcher state guarded above.
    private let drainLock = NSLock()
    private var drainTotals = SpoolDrainer.Result()
    private var timers: [DispatchSourceTimer] = []
    private var watcher: DirectoryWatcher?
    private var localTimer: DispatchSourceTimer?
    private var lastLocalActivity: Date
    private var fastTier = false
    private var stopped = false
    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    private let configuration: HostPumpConfiguration
    let lifecycleDriver: LifecycleDriver
    private let localSources: LocalSourceDriver?
    private let store: SessionStore
    private let spool: EventSpool.Config
    private let now: @Sendable () -> Date

    init(
        configuration: HostPumpConfiguration, lifecycle: LifecycleDriver,
        localSources: LocalSourceDriver?, store: SessionStore,
        spool: EventSpool.Config, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.lifecycleDriver = lifecycle
        self.localSources = localSources
        self.store = store
        self.spool = spool
        self.now = now
        self.lastLocalActivity = now()
    }

    func start() {
        schedule(every: configuration.lifecycleInterval, leeway: .seconds(5)) { [lifecycleDriver] in
            await lifecycleDriver.tick()
        }
        schedule(every: configuration.maintenanceInterval, leeway: .seconds(60)) { [store] in
            await store.performMaintenance()
        }
        schedule(every: configuration.spoolDrainInterval, leeway: .seconds(15)) { [weak self, spool, store] in
            let result = await SpoolDrainer.drain(
                config: spool, apply: { await store.apply($0) })
            self?.recordDrain(result)
        }
        guard let localSources else { return }

        // Watchers are the primary signal; the timer only coalesces bursts and
        // is torn down again once things go quiet.
        let watcher = DirectoryWatcher(queue: queue) { [weak self] in self?.noteLocalActivity() }
        watcher.watch(localSources.watchedDirectories())
        lock.withLock { self.watcher = watcher }
        noteLocalActivity()
    }

    /// One reconciliation at startup, from the same probe and through the
    /// same reducer path as the periodic tick. Recovered sessions start
    /// recovery-stale; without this, a still-running bound process stayed
    /// unclear for a full interval plus leeway after every launch. A dead
    /// process is not ended here: it enters the same missing grace the
    /// periodic tick would give it.
    func startInitialLifecycleTick() {
        _ = launchTracked { [lifecycleDriver] in
            await lifecycleDriver.tick()
        }
    }

    /// Startup spool replay is owned by the same task registry as every
    /// periodic pump, so shutdown can prove it has quiesced too.
    func startInitialSpoolDrain() {
        _ = launchTracked { [weak self, spool, store] in
            let result = await SpoolDrainer.drain(
                config: spool, apply: { await store.apply($0) })
            self?.recordDrain(result)
        }
    }

    /// Totals over every spool drain this process ran.
    ///
    /// The results used to be discarded at both call sites, so a drain that
    /// skipped invalid lines or hit its truncation cap left no trace anywhere.
    /// The spool exists precisely so that events are not lost silently; a drain
    /// that loses some of them without saying so defeats that.
    public func spoolDrainTotals() -> SpoolDrainer.Result {
        drainLock.withLock { drainTotals }
    }

    private func recordDrain(_ result: SpoolDrainer.Result) {
        drainLock.withLock {
            drainTotals.applied += result.applied
            drainTotals.skippedInvalid += result.skippedInvalid
            drainTotals.truncated = drainTotals.truncated || result.truncated
        }
    }

    /// A watched directory changed: switch to the fast tier.
    private func noteLocalActivity() {
        let restart: Bool = lock.withLock {
            guard !stopped else { return false }
            lastLocalActivity = now()
            guard !fastTier || localTimer == nil else { return false }
            fastTier = true
            return true
        }
        guard restart else { return }
        scheduleLocalTimer(
            interval: configuration.localSourceMinimumInterval,
            leeway: .milliseconds(500))
    }

    private func runLocalScan() async {
        guard let localSources else { return }
        guard await localSources.poll() else { return }

        let stamp = now()
        let quiet = lock.withLock {
            stamp.timeIntervalSince(lastLocalActivity) > configuration.localSourceIdleThreshold
        }
        // A standing permission prompt is silence that means the opposite of
        // idle: nobody is writing precisely because the session is blocked on a
        // person. Staying on the fast tier is what lets the dwell threshold and
        // its refresh fire on time instead of up to 15 s late.
        let idle = quiet && !localSources.hasPendingPermissionDeadline
        guard idle else { return }

        // Drop to the slow tier while sessions exist or any roster is
        // readable, and stop entirely only when neither holds. A transcript
        // write does not reliably surface as a vnode event on any directory we
        // can watch, so the watchers are an optimisation and the slow tick is
        // the guarantee. This is exactly what a live run caught: with the timer
        // cancelled outright, a working session decayed to "unknown" after
        // three minutes. An empty but readable roster keeps the slow tick too,
        // because a new session's first write lands deep below the watched
        // roots (a Qwen `projects/<slug>/chats/<id>.jsonl` never raised an
        // event) and would otherwise never be discovered.
        if localSources.hasObservedSessions || localSources.hasReadableRoster {
            let alreadySlow = lock.withLock { !fastTier }
            guard !alreadySlow else { return }
            lock.withLock { fastTier = false }
            // Re-arm the watchers: the set of transcript directories changes
            // as sessions come and go.
            rearmWatchers()
            scheduleLocalTimer(
                interval: configuration.localSourceSlowInterval,
                leeway: .seconds(5))
        } else {
            let timer: DispatchSourceTimer? = lock.withLock {
                fastTier = false
                defer { localTimer = nil }
                return localTimer
            }
            timer?.cancel()
        }
    }

    private func scheduleLocalTimer(interval: TimeInterval, leeway: DispatchTimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            _ = self.launchTracked { [weak self] in
                await self?.runLocalScan()
            }
        }
        let previous: DispatchSourceTimer? = lock.withLock {
            defer { localTimer = timer }
            return localTimer
        }
        previous?.cancel()
        timer.resume()
    }

    private func rearmWatchers() {
        guard let localSources else { return }
        let fresh = DirectoryWatcher(queue: queue) { [weak self] in self?.noteLocalActivity() }
        fresh.watch(localSources.watchedDirectories())
        let previous: DirectoryWatcher? = lock.withLock {
            defer { watcher = fresh }
            return watcher
        }
        previous?.stop()
    }

    private func schedule(
        every interval: TimeInterval, leeway: DispatchTimeInterval,
        _ body: @escaping @Sendable () async -> Void
    ) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            _ = self?.launchTracked(body)
        }
        lock.withLock { timers.append(timer) }
        timer.resume()
    }

    func stop() {
        for task in stopAndCollectTasks() {
            task.cancel()
        }
    }

    /// Stops new work, cooperatively cancels every task already launched by a
    /// pump, and does not return until all of them have left their critical
    /// sections.
    public func stopAndWait() async {
        let tasks = stopAndCollectTasks()
        for task in tasks {
            task.cancel()
        }
        for task in tasks {
            await task.value
        }
    }

    private func stopAndCollectTasks() -> [Task<Void, Never>] {
        lock.lock()
        stopped = true
        let running = timers
        let local = localTimer
        let directoryWatcher = watcher
        let tasks = Array(activeTasks.values)
        timers = []
        localTimer = nil
        watcher = nil
        activeTasks = [:]
        lock.unlock()

        for timer in running { timer.cancel() }
        local?.cancel()
        directoryWatcher?.stop()
        return tasks
    }

    @discardableResult
    private func launchTracked(
        _ body: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never>? {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return nil
        }
        let id = UUID()
        let task = Task { [weak self] in
            await body()
            self?.finishTask(id)
        }
        activeTasks[id] = task
        lock.unlock()
        return task
    }

    private func finishTask(_ id: UUID) {
        _ = lock.withLock {
            activeTasks.removeValue(forKey: id)
        }
    }

    /// Forces one local scan regardless of the timer state. Used on wake, when
    /// vnode events that happened during sleep may never be delivered.
    public func scanLocalSourcesNow() async {
        noteLocalActivity()
        guard
            let task = launchTracked({ [localSources] in
                _ = await localSources?.poll()
            })
        else { return }
        await task.value
    }

    public func localDiagnostics() -> LocalSourceDiagnostics? {
        localSources?.diagnostics()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock(); defer { unlock() }
        return body()
    }
}
