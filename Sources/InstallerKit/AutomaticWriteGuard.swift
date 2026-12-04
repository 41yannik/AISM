import Foundation

/// The brake on unattended writes to configuration files AISM does not own.
///
/// The failure this exists for is measured, not hypothetical: on 2026-07-29 a
/// repair loop wrote 354 entries for a single hook event. `IntegrationGuardian`
/// already bounds the Claude repair it drives, but it is structurally
/// Claude-only (its `repair` hook returns a `HookInstaller.Outcome`), while the
/// 60-second reconcile tick writes for six providers and passed no brake at
/// all. This guard sits at the one place that sees every provider.
///
/// Three independent bounds, because each catches a different way of going
/// wrong:
///
/// - `minimumInterval` stops a fast loop,
/// - `maxWritesPerDay` stops a slow one,
/// - `maxWritesPerProcess` is the backstop that holds even if a caller
///   misbehaves in a way the other two do not model. It never resets while the
///   process runs, which is the point: a bug that writes on every tick hits a
///   ceiling instead of running until someone notices the disk.
///
/// Only *changing* writes count. A quiet tick that finds everything in order is
/// free, so a healthy installation is never rationed.
public final class AutomaticWriteGuard: @unchecked Sendable {

    /// The process-wide instance the app's reconcile tick uses. Explicit user
    /// actions and the CLI deliberately do not go through it: a person who asks
    /// for a repair is not an unattended loop.
    public static let shared = AutomaticWriteGuard()

    public struct Limits: Equatable, Sendable {
        public var minimumInterval: TimeInterval
        public var maxWritesPerDay: Int
        public var maxWritesPerProcess: Int

        /// Interval and daily budget mirror `IntegrationRepairPolicy` so the two
        /// brakes cannot disagree. The per-process ceiling is the operator
        /// decision of 2026-08-18: clearly above what installation plus a few
        /// genuine repairs need, and far below the 354 of the incident.
        public init(
            minimumInterval: TimeInterval = 300,
            maxWritesPerDay: Int = 3,
            maxWritesPerProcess: Int = 20
        ) {
            self.minimumInterval = minimumInterval
            self.maxWritesPerDay = maxWritesPerDay
            self.maxWritesPerProcess = maxWritesPerProcess
        }
    }

    /// Why a tick was not allowed to write. Every value is a stable, contentless
    /// token: it names a budget, never a path or a file's contents.
    public enum Refusal: String, Equatable, Sendable {
        case tooSoon
        case dailyBudgetExhausted
        case processBudgetExhausted
        /// The user uninstalled. Reinstalling behind their back would be the app
        /// contradicting an explicit decision.
        case uninstalled
    }

    private let limits: Limits
    private let lock = NSLock()
    private var writesThisProcess = 0
    private var writeTimes: [Date] = []
    private var suspended = false

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    /// Whether a reconcile run may attempt changing writes now.
    ///
    /// Asked *before* the run, so an exhausted budget means no write is even
    /// attempted, rather than a write that is undone afterwards.
    public func permitWrites(now: Date = Date()) -> Refusal? {
        lock.lock()
        defer { lock.unlock() }

        if suspended { return .uninstalled }
        if writesThisProcess >= limits.maxWritesPerProcess {
            return .processBudgetExhausted
        }
        let dayAgo = now.addingTimeInterval(-86_400)
        let recent = writeTimes.filter { $0 > dayAgo }
        if recent.count >= limits.maxWritesPerDay {
            return .dailyBudgetExhausted
        }
        if let last = recent.max(), now.timeIntervalSince(last) < limits.minimumInterval {
            return .tooSoon
        }
        return nil
    }

    /// Records that a run actually changed something. A run that found nothing
    /// to do must not call this, or a healthy installation would ration itself
    /// out of its own budget.
    public func recordWrite(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        writesThisProcess += 1
        let dayAgo = now.addingTimeInterval(-86_400)
        writeTimes = writeTimes.filter { $0 > dayAgo }
        writeTimes.append(now)
    }

    /// Stops unattended writes for the rest of the process after a deliberate
    /// uninstall. Without this the 60-second tick would restore every entry the
    /// user just removed, within a minute, and the uninstall would look broken
    /// rather than overruled. An explicit install or repair is unaffected: it is
    /// a new decision by the same user, and it does not pass this guard.
    public func suspendForUninstall() {
        lock.lock()
        defer { lock.unlock() }
        suspended = true
    }

    /// Re-enables unattended writes after an explicit install.
    public func resumeAfterInstall() {
        lock.lock()
        defer { lock.unlock() }
        suspended = false
    }

    /// Number of changing writes this process has made. Diagnostics only.
    public var writeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return writesThisProcess
    }
}
