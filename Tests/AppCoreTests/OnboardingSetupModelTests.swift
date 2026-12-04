import XCTest
import UIModel
@testable import AppCore

@MainActor
final class OnboardingSetupModelTests: XCTestCase {
    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    final class SpyIntegration: OnboardingIntegrationControlling {
        var calls: [String] = []
        var installResult = OnboardingIntegrationResult()
        var declineResult = OnboardingIntegrationResult()
        func install() -> OnboardingIntegrationResult { calls.append("install"); return installResult }
        func decline() -> OnboardingIntegrationResult { calls.append("decline"); return declineResult }
    }

    final class FakeSelfTest: OnboardingSelfTesting, @unchecked Sendable {
        var runs = 0
        let report: OnboardingSelfTestReport
        init(passed: Bool) {
            report = OnboardingSelfTestReport(
                checks: [
                    .init(check: .relayPath, passed: true, detail: "ok"),
                    .init(
                        check: .unixSocket, passed: passed, detail: "kein Signal",
                        repairAction: "App neu starten"),
                ],
                duration: 0.25)
        }
        func run() async -> OnboardingSelfTestReport { runs += 1; return report }
    }

    private func make(
        store: SettingsStore? = nil, passed: Bool = true
    ) -> (OnboardingSetupModel, SettingsStore, SpyIntegration, FakeSelfTest) {
        let store = store ?? SettingsStore(backing: MemoryKeyValueStore())
        let spy = SpyIntegration()
        let selfTest = FakeSelfTest(passed: passed)
        let model = OnboardingSetupModel(
            settingsStore: store, selfTestService: selfTest, integration: spy)
        return (model, store, spy, selfTest)
    }

    private func completedStore(optedOut: Bool = false) throws -> SettingsStore {
        let store = SettingsStore(backing: MemoryKeyValueStore())
        store.onboardingCompleted = true
        if optedOut { try store.recordProviderSetupOptOut() }
        return store
    }

    // MARK: Consent gating

    func testNothingIsInstalledBeforeTheToolsPageIsLeft() {
        let (model, _, spy, _) = make()
        XCTAssertEqual(model.step, .welcome)
        XCTAssertTrue(model.state.integrationConsent, "on by default")
        model.advance()
        XCTAssertEqual(model.step, .tools)
        XCTAssertEqual(spy.calls, [], "arriving on the tools page must not install anything")
    }

    func testConsentInstallsOnceWhenLeavingTheToolsPage() {
        let (model, store, spy, _) = make()
        model.advance(); model.advance()
        XCTAssertEqual(model.step, .features)
        XCTAssertEqual(spy.calls, ["install"])
        XCTAssertEqual(store.onboardingSetupStep, .features)
    }

    func testDecliningRecordsTheOptOutPathAndInstallsNothing() {
        let (model, _, spy, _) = make()
        model.advance()
        model.setIntegrationConsent(false)
        model.advance()
        XCTAssertEqual(spy.calls, ["decline"])
        XCTAssertEqual(model.step, .features)
    }

    func testAnswerThatCannotBeRecordedKeepsSetupOnTheToolsPage() {
        let (model, store, spy, _) = make()
        spy.declineResult = OnboardingIntegrationResult(canContinue: false, warning: "nicht gespeichert")
        model.advance()
        model.setIntegrationConsent(false)
        model.advance()
        XCTAssertEqual(model.step, .tools)
        XCTAssertEqual(store.onboardingSetupStep, .tools)
        XCTAssertEqual(model.integrationWarning, "nicht gespeichert")
    }

    func testInstallFailureIsReportedButDoesNotTrapTheUser() {
        let (model, _, spy, _) = make()
        spy.installResult = OnboardingIntegrationResult(warning: "Claude Code hat Hooks deaktiviert")
        model.advance(); model.advance()
        XCTAssertEqual(model.step, .features)
        XCTAssertEqual(model.integrationWarning, "Claude Code hat Hooks deaktiviert")
    }

    func testFailedInstallIsRetriedOnTheNextWeiter() {
        let (model, _, spy, _) = make()
        spy.installResult = OnboardingIntegrationResult(warning: "Claude Code hat Hooks deaktiviert")
        model.advance(); model.advance()
        XCTAssertEqual(spy.calls, ["install"])
        spy.installResult = OnboardingIntegrationResult()
        model.goBack(); model.advance()
        XCTAssertEqual(spy.calls, ["install", "install"], "a failed install is not settled")
        XCTAssertNil(model.integrationWarning)
        model.goBack(); model.advance()
        XCTAssertEqual(spy.calls, ["install", "install"], "a clean install is applied once")
    }

    func testWalkingBackAndForthDoesNotApplyTheSameAnswerTwice() {
        let (model, _, spy, _) = make()
        model.advance(); model.advance()
        model.goBack(); model.advance()
        XCTAssertEqual(spy.calls, ["install"])
        model.goBack()
        model.setIntegrationConsent(false)
        model.advance()
        XCTAssertEqual(spy.calls, ["install", "decline"])
    }

    // MARK: Existing users (setup completed earlier)

    func testRerunningTheIntroductionChangesNothingForAnInstalledUser() throws {
        let (model, store, spy, _) = make(store: try completedStore())
        XCTAssertTrue(model.state.integrationConsent)
        model.advance(); model.advance()
        XCTAssertEqual(spy.calls, [], "must not reinstall for a user who already completed setup")
        XCTAssertTrue(model.finish())
        XCTAssertTrue(store.onboardingCompleted)
    }

    func testRerunningKeepsAnEarlierOptOutAndDoesNotRemoveAgain() throws {
        let (model, _, spy, _) = make(store: try completedStore(optedOut: true))
        XCTAssertFalse(model.state.integrationConsent, "reflects the standing opt-out")
        model.advance(); model.advance()
        XCTAssertEqual(spy.calls, [])
    }

    func testChangingTheAnswerOnRerunIsTheOnlyWayToApplyAnything() throws {
        let (model, _, spy, _) = make(store: try completedStore())
        model.advance()
        model.setIntegrationConsent(false)
        model.advance()
        XCTAssertEqual(spy.calls, ["decline"])
    }

    // MARK: Persistence of the step

    func testLegacyStoredStepRestoresBeforeTheConsentPage() {
        let backing = MemoryKeyValueStore()
        backing.strings["de.yannik.AISessionMonitor.onboardingStep"] = "systemCheck"
        let (model, _, spy, _) = make(store: SettingsStore(backing: backing))
        XCTAssertEqual(model.step, .tools)
        model.advance()
        XCTAssertEqual(spy.calls, ["install"], "a migrated user is asked and answered once")
    }

    func testClosingOnTheLastPageDoesNotReapplyOnRelaunch() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        let (first, _, _, _) = make(store: store)
        first.advance(); first.advance()
        let (relaunched, _, spy, _) = make(store: store)
        XCTAssertEqual(relaunched.step, .features)
        relaunched.goBack()
        relaunched.advance()
        XCTAssertEqual(spy.calls, [])
    }

    func testBackNavigationStopsAtTheFirstPage() {
        let (model, store, _, _) = make()
        model.goBack()
        XCTAssertEqual(model.step, .welcome)
        XCTAssertEqual(store.onboardingSetupStep, .welcome)
    }

    // MARK: Self-test is a warning, never a gate

    func testFailedSelfTestShowsAsWarningWithTheFailingChecksAndStillFinishes() async {
        let (model, store, _, _) = make(passed: false)
        model.advance(); model.advance()
        await model.runSelfTest()
        guard case .failed(let failures) = model.selfTest else {
            return XCTFail("expected failed, got \(model.selfTest)")
        }
        XCTAssertEqual(failures.map(\.title), ["Testsignal kam nicht an"])
        XCTAssertEqual(failures.first?.repair, "App neu starten")
        XCTAssertTrue(model.selfTest.isWarning)
        XCTAssertFalse(model.selfTest.isPassed, "a failure is never shown as success")
        XCTAssertTrue(model.finish())
        XCTAssertTrue(store.onboardingCompleted)
    }

    /// A failure line never uses the success wording of the same check.
    func testEveryFailingCheckIsNamedByItsFailureWording() {
        for check in OnboardingSelfTestCheck.allCases {
            let report = OnboardingSelfTestReport(
                checks: [.init(check: check, passed: false, detail: "x")], duration: 0.1)
            guard case .failed(let failures) = OnboardingSelfTestSummary.from(report) else {
                return XCTFail("\(check) should fail")
            }
            XCTAssertEqual(failures.map(\.title), [check.failureTitle])
            XCTAssertNotEqual(check.failureTitle, check.title, "\(check)")
        }
        XCTAssertEqual(
            Set(OnboardingSelfTestCheck.allCases.map(\.failureTitle)).count,
            OnboardingSelfTestCheck.allCases.count)
    }

    func testPassedSelfTestIsPassedWithItsDuration() async {
        let (model, _, _, selfTest) = make(passed: true)
        model.advance(); model.advance()
        await model.runSelfTest()
        XCTAssertEqual(model.selfTest, .passed(duration: 0.25))
        XCTAssertFalse(model.selfTest.isWarning)
        XCTAssertEqual(selfTest.runs, 1)
        await model.runSelfTest()
        XCTAssertEqual(selfTest.runs, 2, "Erneut prüfen runs it again")
    }

    func testDeclinedIntegrationSkipsTheTestAndNeverReadsAsPassed() async {
        let (model, _, _, selfTest) = make()
        model.advance()
        model.setIntegrationConsent(false)
        model.advance()
        await model.runSelfTest()
        XCTAssertEqual(model.selfTest, .integrationDeclined)
        XCTAssertTrue(model.selfTest.isWarning)
        XCTAssertFalse(model.selfTest.isPassed)
        XCTAssertEqual(selfTest.runs, 0)
    }

    func testChangingTheAnswerResetsAStaleSelfTestResult() async {
        let (model, _, _, _) = make(passed: true)
        model.advance(); model.advance()
        await model.runSelfTest()
        model.goBack()
        XCTAssertEqual(model.selfTest, .notRun)
    }

    // MARK: Finish

    func testFinishOnlyOnTheLastPage() {
        let (model, store, _, _) = make()
        XCTAssertFalse(model.finish())
        model.advance()
        XCTAssertFalse(model.finish())
        XCTAssertFalse(store.onboardingCompleted)
        model.advance()
        XCTAssertTrue(model.finish())
        XCTAssertTrue(store.onboardingCompleted)
    }
}
