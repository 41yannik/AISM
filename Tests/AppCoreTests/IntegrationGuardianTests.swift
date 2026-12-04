import XCTest
import InstallerKit
import Persistence
@testable import AppCore

@MainActor
final class IntegrationGuardianTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 1_000_000)
    let brokenCommand = "/gone/AISessionMonitor relay"

    /// Recording double for the repair side effect.
    final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var repairCalls = 0
        var appended: [IntegrationRepairRecord] = []
        var repairResult: Result<HookInstaller.Outcome, Error> =
            .success(HookInstaller.Outcome(changed: true, backupURL: nil))

        func repair() throws -> HookInstaller.Outcome {
            lock.lock(); defer { lock.unlock() }
            repairCalls += 1
            return try repairResult.get()
        }
        func append(_ record: IntegrationRepairRecord) {
            lock.lock(); defer { lock.unlock() }
            appended.append(record)
        }
        func recent() -> [IntegrationRepairRecord] {
            lock.lock(); defer { lock.unlock() }
            return appended
        }
    }

    struct StubError: Error {}

    private func guardian(
        integration: IntegrationStatus,
        hooks hookStatus: HookInstaller.HookInstallationStatus,
        recorder: Recorder,
        now: Date? = nil,
        policy: IntegrationRepairPolicy = .init()
    ) -> IntegrationGuardian {
        let stamp = now ?? base
        return IntegrationGuardian(
            hooks: IntegrationGuardian.Hooks(
                status: { integration },
                hookStatus: { hookStatus },
                repair: { try recorder.repair() },
                appendAudit: { recorder.append($0) },
                recentAudit: { recorder.recent() },
                now: { stamp }),
            policy: policy)
    }

    // MARK: Decision table (pure)

    func testRepairsBrokenTargetEvenWhenHooksLookComplete() {
        XCTAssertEqual(
            IntegrationGuardian.decide(
                integration: .brokenTarget(installed: brokenCommand, reason: .missing),
                hooks: .complete),
            .repair(previous: "brokenTarget.missing"))
    }

    func testRepairsPointsElsewhereAndNotInstalled() {
        XCTAssertEqual(
            IntegrationGuardian.decide(
                integration: .pointsElsewhere(installed: "/old/aism relay"),
                hooks: .complete),
            .repair(previous: "pointsElsewhere"))
        XCTAssertEqual(
            IntegrationGuardian.decide(integration: .notInstalled, hooks: .missing),
            .repair(previous: "notInstalled"))
    }

    func testRepairsMissingManagedEventsWhenPathMatches() {
        XCTAssertEqual(
            IntegrationGuardian.decide(
                integration: .matches,
                hooks: .partial(missing: ["Stop"], conflicting: [])),
            .repair(previous: "matches"))
    }

    func testNothingToDoWhenCompleteAndMatching() {
        XCTAssertEqual(
            IntegrationGuardian.decide(integration: .matches, hooks: .complete),
            .nothingToDo)
    }

    /// Hooks switched off globally is a decision by the user or their
    /// organisation. Rewriting entries would silently contradict it.
    func testNeverRepairsWhenHooksDisabledGlobally() {
        XCTAssertEqual(
            IntegrationGuardian.decide(
                integration: .brokenTarget(installed: brokenCommand, reason: .missing),
                hooks: .disabledGlobally),
            .refuse(previous: "brokenTarget.missing", reason: "disabledGlobally"))
    }

    /// A file we cannot parse must never be overwritten: we would destroy
    /// content we never understood.
    func testNeverRepairsUnreadableSettings() {
        XCTAssertEqual(
            IntegrationGuardian.decide(integration: .notInstalled, hooks: .unreadable),
            .refuse(previous: "notInstalled", reason: "unreadableSettings"))
        XCTAssertEqual(
            IntegrationGuardian.decide(integration: .notInstalled, hooks: .malformed),
            .refuse(previous: "notInstalled", reason: "malformedSettings"))
    }

    func testIdentifierCarriesTheProbeReasonButNeverThePath() {
        XCTAssertEqual(
            IntegrationGuardian.identifier(
                for: .brokenTarget(installed: "/secret/place/aism relay", reason: .notExecutable)),
            "brokenTarget.notExecutable")
    }

    // MARK: evaluate

    func testEvaluateRepairsAndRecordsBackupFileNameOnly() throws {
        let recorder = Recorder()
        recorder.repairResult = .success(
            HookInstaller.Outcome(
                changed: true,
                backupURL: URL(fileURLWithPath: "/Users/x/.claude/settings.backup-42.json")))
        let record = try XCTUnwrap(
            guardian(
                integration: .brokenTarget(installed: brokenCommand, reason: .missing),
                hooks: .complete, recorder: recorder
            ).evaluate(trigger: "launch"))

        XCTAssertEqual(recorder.repairCalls, 1)
        XCTAssertEqual(record.outcome, "repaired")
        XCTAssertEqual(record.trigger, "launch")
        XCTAssertEqual(record.backupFileName, "settings.backup-42.json")
        XCTAssertFalse(
            try XCTUnwrap(record.backupFileName).contains("/"),
            "a full path must never reach the audit log")
        XCTAssertEqual(recorder.appended.count, 1)
    }

    func testEvaluateReturnsNilAndDoesNotRepairWhenHealthy() {
        let recorder = Recorder()
        XCTAssertNil(
            guardian(integration: .matches, hooks: .complete, recorder: recorder)
                .evaluate(trigger: "launch"))
        XCTAssertEqual(recorder.repairCalls, 0)
        XCTAssertTrue(recorder.appended.isEmpty)
    }

    func testEvaluateRecordsUnchangedWhenNothingNeededWriting() throws {
        let recorder = Recorder()
        recorder.repairResult = .success(HookInstaller.Outcome(changed: false, backupURL: nil))
        let record = try XCTUnwrap(
            guardian(integration: .notInstalled, hooks: .missing, recorder: recorder)
                .evaluate(trigger: "manual"))
        XCTAssertEqual(record.outcome, "unchanged")
    }

    /// 2026-10-01: a repair whose expected target was itself the deleted
    /// bundle wrote an "unchanged" record every few seconds and evicted the
    /// whole audit history. The dead end is recorded once per day.
    func testIneffectiveRepairIsRecordedOncePerDay() {
        let recorder = Recorder()
        recorder.repairResult = .success(HookInstaller.Outcome(changed: false, backupURL: nil))
        let broken = IntegrationStatus.brokenTarget(installed: brokenCommand, reason: .missing)
        for offset in stride(from: 0.0, through: 600.0, by: 10.0) {
            _ = guardian(
                integration: broken, hooks: .complete, recorder: recorder,
                now: base.addingTimeInterval(offset)
            )
            .evaluate(trigger: "healthRefresh")
        }
        XCTAssertEqual(recorder.appended.map(\.outcome), ["unchanged"])

        _ = guardian(
            integration: broken, hooks: .complete, recorder: recorder,
            now: base.addingTimeInterval(25 * 60 * 60)
        )
        .evaluate(trigger: "healthRefresh")
        XCTAssertEqual(recorder.appended.count, 2, "a day later the dead end is reported again")
    }

    func testIneffectiveRepairDoesNotHideARealRepairLater() throws {
        let recorder = Recorder()
        recorder.repairResult = .success(HookInstaller.Outcome(changed: false, backupURL: nil))
        let broken = IntegrationStatus.brokenTarget(installed: brokenCommand, reason: .missing)
        _ = guardian(integration: broken, hooks: .complete, recorder: recorder)
            .evaluate(trigger: "healthRefresh")
        recorder.repairResult = .success(HookInstaller.Outcome(changed: true, backupURL: nil))
        let record = try XCTUnwrap(
            guardian(
                integration: broken, hooks: .complete, recorder: recorder,
                now: base.addingTimeInterval(30)
            )
            .evaluate(trigger: "healthRefresh"))
        XCTAssertEqual(record.outcome, "repaired")
    }

    func testEvaluateRecordsWriteFailure() throws {
        let recorder = Recorder()
        recorder.repairResult = .failure(StubError())
        let record = try XCTUnwrap(
            guardian(integration: .notInstalled, hooks: .missing, recorder: recorder)
                .evaluate(trigger: "launch"))
        XCTAssertEqual(record.outcome, "failed.writeFailed")
    }

    // MARK: Rate limiting — the anti-flap guard

    func testRespectsMinimumIntervalBetweenRepairs() {
        let recorder = Recorder()
        let policy = IntegrationRepairPolicy(maxAutomaticRepairsPerDay: 3, minimumInterval: 300)
        let broken = IntegrationStatus.brokenTarget(installed: brokenCommand, reason: .missing)

        _ = guardian(
            integration: broken, hooks: .complete, recorder: recorder,
            now: base, policy: policy
        ).evaluate(trigger: "launch")
        XCTAssertEqual(recorder.repairCalls, 1)

        _ = guardian(
            integration: broken, hooks: .complete, recorder: recorder,
            now: base.addingTimeInterval(120), policy: policy
        )
        .evaluate(trigger: "healthRefresh")
        XCTAssertEqual(recorder.repairCalls, 1, "second repair inside the interval must be refused")
        XCTAssertEqual(recorder.appended.last?.outcome, "failed.rateLimited")

        _ = guardian(
            integration: broken, hooks: .complete, recorder: recorder,
            now: base.addingTimeInterval(400), policy: policy
        )
        .evaluate(trigger: "healthRefresh")
        XCTAssertEqual(recorder.repairCalls, 2, "after the interval a repair is allowed again")
    }

    func testStopsAfterDailyBudget() {
        let recorder = Recorder()
        let policy = IntegrationRepairPolicy(maxAutomaticRepairsPerDay: 2, minimumInterval: 0)
        let broken = IntegrationStatus.brokenTarget(installed: brokenCommand, reason: .missing)

        for offset in [0.0, 60.0, 120.0, 180.0] {
            _ = guardian(
                integration: broken, hooks: .complete, recorder: recorder,
                now: base.addingTimeInterval(offset), policy: policy
            )
            .evaluate(trigger: "healthRefresh")
        }
        XCTAssertEqual(recorder.repairCalls, 2)
        XCTAssertEqual(recorder.appended.last?.outcome, "failed.dailyBudgetExhausted")

        // A day later the budget is available again.
        _ = guardian(
            integration: broken, hooks: .complete, recorder: recorder,
            now: base.addingTimeInterval(25 * 60 * 60), policy: policy
        )
        .evaluate(trigger: "launch")
        XCTAssertEqual(recorder.repairCalls, 3)
    }

    func testRefusalIsRecordedOnlyOncePerDay() {
        let recorder = Recorder()
        for offset in [0.0, 60.0, 3600.0] {
            _ = guardian(
                integration: .notInstalled, hooks: .disabledGlobally, recorder: recorder,
                now: base.addingTimeInterval(offset)
            ).evaluate(trigger: "healthRefresh")
        }
        XCTAssertEqual(recorder.appended.count, 1)
        XCTAssertEqual(recorder.repairCalls, 0)
    }

    /// The audit log is a 20-record ring buffer shared with the provider
    /// reconcile, whose entries also carry `outcome == "repaired"`. Counting
    /// them as this guardian's repairs mixed two populations, and a burst of
    /// them could push the guardian's own history out of the window entirely,
    /// so the budget could read too high or too low depending on what happened
    /// to be in the buffer.
    func testProviderEntriesDoNotSpendTheGuardianBudget() {
        let recorder = Recorder()
        // A full buffer of foreign entries, all of them "repairs".
        for index in 0..<20 {
            recorder.append(
                IntegrationRepairRecord(
                    at: base.addingTimeInterval(Double(index)),
                    previous: "provider.codex",
                    outcome: "repaired",
                    backupFileName: nil,
                    trigger: "healthRefresh"))
        }

        let notice = guardian(
            integration: .brokenTarget(installed: brokenCommand, reason: .missing),
            hooks: .complete,
            recorder: recorder,
            now: base.addingTimeInterval(100)
        ).evaluate(trigger: "healthRefresh")

        XCTAssertEqual(recorder.repairCalls, 1, "the guardian's own budget was untouched")
        XCTAssertEqual(notice?.repaired, true)
    }

    /// Counter-check: the guardian's own repairs still spend its budget.
    func testOwnRepairsStillSpendTheBudget() {
        let recorder = Recorder()
        for index in 0..<3 {
            recorder.append(
                IntegrationRepairRecord(
                    at: base.addingTimeInterval(Double(index)),
                    previous: "brokenTarget.missing",
                    outcome: "repaired",
                    backupFileName: nil,
                    trigger: "healthRefresh"))
        }

        _ = guardian(
            integration: .brokenTarget(installed: brokenCommand, reason: .missing),
            hooks: .complete,
            recorder: recorder,
            now: base.addingTimeInterval(100)
        ).evaluate(trigger: "healthRefresh")

        XCTAssertEqual(recorder.repairCalls, 0, "three own repairs exhaust the daily budget")
    }

    // MARK: Unattended-write gate (consent, opt-out)

    private func gated(
        mayRepair: Bool, integration: IntegrationStatus = .notInstalled,
        hooks hookStatus: HookInstaller.HookInstallationStatus = .missing, recorder: Recorder
    ) -> IntegrationGuardian {
        IntegrationGuardian(
            hooks: IntegrationGuardian.Hooks(
                status: { integration },
                hookStatus: { hookStatus },
                repair: { try recorder.repair() },
                appendAudit: { recorder.append($0) },
                recentAudit: { recorder.recent() },
                now: { self.base },
                mayRepair: { mayRepair }))
    }

    /// Fresh Mac before the consent: the guardian would install on
    /// `.notInstalled`, so it has to stay completely silent.
    func testGateClosedMeansNoWriteAndNoRecordOnAFreshMac() {
        let recorder = Recorder()
        XCTAssertNil(gated(mayRepair: false, recorder: recorder).evaluate(trigger: "launch"))
        XCTAssertEqual(recorder.repairCalls, 0)
        XCTAssertTrue(recorder.appended.isEmpty)
    }

    func testGateClosedAlsoSilencesRefusalRecords() {
        let recorder = Recorder()
        XCTAssertNil(
            gated(mayRepair: false, hooks: .disabledGlobally, recorder: recorder)
                .evaluate(trigger: "launch"))
        XCTAssertTrue(recorder.appended.isEmpty)
    }

    /// A completed, consented installation keeps its repair.
    func testGateOpenKeepsRepairingAnExistingInstallation() {
        let recorder = Recorder()
        let record = gated(
            mayRepair: true, integration: .pointsElsewhere(installed: brokenCommand),
            hooks: .complete, recorder: recorder
        ).evaluate(trigger: "launch")
        XCTAssertEqual(recorder.repairCalls, 1)
        XCTAssertEqual(record?.outcome, "repaired")
    }

    func testDefaultHooksLeaveTheGateOpen() {
        let recorder = Recorder()
        _ = guardian(integration: .notInstalled, hooks: .missing, recorder: recorder)
            .evaluate(trigger: "launch")
        XCTAssertEqual(recorder.repairCalls, 1)
    }
}
