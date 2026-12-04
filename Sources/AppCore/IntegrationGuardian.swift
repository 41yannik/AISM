import Foundation
import InstallerKit
import Persistence

/// Bounds on unattended writes to a file the app does not own.
public struct IntegrationRepairPolicy: Equatable, Sendable {
    public var maxAutomaticRepairsPerDay: Int
    public var minimumInterval: TimeInterval

    public init(maxAutomaticRepairsPerDay: Int = 3, minimumInterval: TimeInterval = 300) {
        self.maxAutomaticRepairsPerDay = maxAutomaticRepairsPerDay
        self.minimumInterval = minimumInterval
    }
}

/// Repairs a broken or stale relay registration without asking, and records
/// every decision so the change stays auditable.
///
/// The measured failure this exists for: settings.json still named our command
/// while the bundle behind it had been deleted, so every hook failed silently
/// and nothing in the product noticed. Automatic repair is only safe because
/// it refuses in exactly the cases where a rewrite would destroy intent
/// (`disabledGlobally`, `unreadable`) and because it is rate limited, so an
/// unrepairable file cannot turn into a rewrite loop.
public struct IntegrationGuardian: Sendable {

    public struct Hooks: Sendable {
        public var status: @Sendable () -> IntegrationStatus
        public var hookStatus: @Sendable () -> HookInstaller.HookInstallationStatus
        public var repair: @Sendable () throws -> HookInstaller.Outcome
        public var appendAudit: @Sendable (IntegrationRepairRecord) -> Void
        public var recentAudit: @Sendable () -> [IntegrationRepairRecord]
        public var now: @Sendable () -> Date
        /// False while no unattended write may happen (a standing opt-out, or
        /// first-run setup that has not asked for consent yet). The guardian
        /// then does nothing at all, not even record a refusal. Main-actor
        /// isolated because the gate lives in the main-actor settings store;
        /// the compiler, not a comment, keeps every read on main.
        public var mayRepair: @MainActor @Sendable () -> Bool

        public init(
            status: @escaping @Sendable () -> IntegrationStatus,
            hookStatus: @escaping @Sendable () -> HookInstaller.HookInstallationStatus,
            repair: @escaping @Sendable () throws -> HookInstaller.Outcome,
            appendAudit: @escaping @Sendable (IntegrationRepairRecord) -> Void,
            recentAudit: @escaping @Sendable () -> [IntegrationRepairRecord],
            now: @escaping @Sendable () -> Date = { Date() },
            mayRepair: @escaping @MainActor @Sendable () -> Bool = { true }
        ) {
            self.status = status
            self.hookStatus = hookStatus
            self.repair = repair
            self.appendAudit = appendAudit
            self.recentAudit = recentAudit
            self.now = now
            self.mayRepair = mayRepair
        }
    }

    /// What the decision table concluded, before any I/O happened.
    public enum Decision: Equatable, Sendable {
        case nothingToDo
        case repair(previous: String)
        case refuse(previous: String, reason: String)
    }

    private let hooks: Hooks
    private let policy: IntegrationRepairPolicy

    public init(hooks: Hooks, policy: IntegrationRepairPolicy = .init()) {
        self.hooks = hooks
        self.policy = policy
    }

    /// Pure decision table. Separated from `evaluate` so every row is testable
    /// without a filesystem.
    public static func decide(
        integration: IntegrationStatus,
        hooks hookStatus: HookInstaller.HookInstallationStatus
    ) -> Decision {
        let previous = identifier(for: integration)
        switch hookStatus {
        case .disabledGlobally:
            // The user or an enterprise policy switched hooks off. Rewriting
            // entries would silently contradict that decision.
            return .refuse(previous: previous, reason: "disabledGlobally")
        case .malformed:
            return .refuse(previous: previous, reason: "malformedSettings")
        case .unreadable:
            // Never overwrite a file we cannot parse: we would destroy content
            // we never understood.
            return .refuse(previous: previous, reason: "unreadableSettings")
        case .complete, .partial, .missing:
            break
        }

        switch integration {
        case .brokenTarget, .pointsElsewhere, .notInstalled:
            return .repair(previous: previous)
        case .matches:
            if case .complete = hookStatus { return .nothingToDo }
            return .repair(previous: previous)
        }
    }

    /// Runs the decision, applies the rate limit, performs the repair and
    /// records the outcome. Returns the recorded entry, or nil when there was
    /// nothing to do.
    @discardableResult
    @MainActor
    public func evaluate(trigger: String) -> IntegrationRepairRecord? {
        guard hooks.mayRepair() else { return nil }
        let decision = Self.decide(integration: hooks.status(), hooks: hooks.hookStatus())
        let now = hooks.now()

        switch decision {
        case .nothingToDo:
            return nil

        case .refuse(let previous, let reason):
            // Recorded at most once per day so a permanently refused state does
            // not fill the log.
            guard !hasRecentRefusal(reason: reason, now: now) else { return nil }
            return record(
                IntegrationRepairRecord(
                    at: now, previous: previous, outcome: "failed.\(reason)",
                    backupFileName: nil, trigger: trigger))

        case .repair(let previous):
            if let blocked = rateLimitReason(now: now) {
                guard !hasRecentRefusal(reason: blocked, now: now) else { return nil }
                return record(
                    IntegrationRepairRecord(
                        at: now, previous: previous, outcome: "failed.\(blocked)",
                        backupFileName: nil, trigger: trigger))
            }
            do {
                let outcome = try hooks.repair()
                // A repair that wrote nothing although the status still asked
                // for one is a dead end, not news: measured 2026-10-01 as an
                // "unchanged" record every few seconds that evicted the whole
                // 20-record history. Record the same dead end once per day.
                if !outcome.changed,
                    hasRecent(outcome: "unchanged", previous: previous, now: now)
                {
                    return nil
                }
                return record(
                    IntegrationRepairRecord(
                        at: now, previous: previous,
                        outcome: outcome.changed ? "repaired" : "unchanged",
                        backupFileName: outcome.backupURL?.lastPathComponent,
                        trigger: trigger))
            } catch {
                return record(
                    IntegrationRepairRecord(
                        at: now, previous: previous, outcome: "failed.writeFailed",
                        backupFileName: nil, trigger: trigger))
            }
        }
    }

    // MARK: Helpers

    /// Fixed identifiers only: never the installed path, which would put a
    /// filesystem location into a log that is shown in the UI.
    static func identifier(for status: IntegrationStatus) -> String {
        switch status {
        case .matches: return "matches"
        case .notInstalled: return "notInstalled"
        case .pointsElsewhere: return "pointsElsewhere"
        case .brokenTarget(_, let reason): return "brokenTarget.\(reason.rawValue)"
        }
    }

    /// The guardian's own entries in the shared audit log.
    ///
    /// The log is a 20-record ring buffer that also takes one entry per provider
    /// reconcile, and those carry `outcome == "repaired"` too. Counting them as
    /// this guardian's repairs mixed two populations: a burst of provider
    /// entries could push the guardian's own history out of the buffer, so its
    /// budget could read too high or too low depending on what happened to be
    /// in the window. Provider entries are marked by their `previous` field and
    /// are excluded here; their own brake is AutomaticWriteGuard.
    private func ownRecords() -> [IntegrationRepairRecord] {
        hooks.recentAudit().filter { !$0.previous.hasPrefix("provider.") }
    }

    private func rateLimitReason(now: Date) -> String? {
        let records = ownRecords()
        let repairs = records.filter(\.repaired)
        if let last = repairs.map(\.at).max(),
            now.timeIntervalSince(last) < policy.minimumInterval
        {
            return "rateLimited"
        }
        let lastDay = repairs.filter { now.timeIntervalSince($0.at) < 24 * 60 * 60 }
        if lastDay.count >= policy.maxAutomaticRepairsPerDay { return "dailyBudgetExhausted" }
        return nil
    }

    private func hasRecentRefusal(reason: String, now: Date) -> Bool {
        ownRecords().contains {
            $0.outcome == "failed.\(reason)" && now.timeIntervalSince($0.at) < 24 * 60 * 60
        }
    }

    private func hasRecent(outcome: String, previous: String, now: Date) -> Bool {
        ownRecords().contains {
            $0.outcome == outcome && $0.previous == previous
                && now.timeIntervalSince($0.at) < 24 * 60 * 60
        }
    }

    private func record(_ entry: IntegrationRepairRecord) -> IntegrationRepairRecord {
        hooks.appendAudit(entry)
        return entry
    }
}
