import AppKit
import Combine
import SwiftUI
import XCTest
import UIModel
@testable import AppCore
@testable import AppKitUI

/// Same rule as the settings (operator, 2026-10-01): every control on a setup
/// page is a recorded `Settings*` control, the page shows exactly the expected
/// ones, and performing each one visibly changes something.
@MainActor
final class OnboardingControlInventoryTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func controls(_ fixture: OnboardingFixture) async -> [String: SettingsControlRecord] {
        let recorder = SettingsControlRecorder()
        let (_, window) = hostOnboarding(
            fixture.view.environment(\.settingsControlRecorder, recorder),
            size: OnboardingWindowLayout.preferredContentSize)
        windows.append(window)
        // The features page runs its self-test on appear; let it settle.
        try? await Task.sleep(nanoseconds: 500_000_000)
        return recorder.records
    }

    private func assertExactly(
        _ records: [String: SettingsControlRecord], _ expected: Set<String>,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = Set(records.keys)
        XCTAssertTrue(
            expected.subtracting(found).isEmpty,
            "controls missing: \(expected.subtracting(found).sorted())", file: file, line: line)
        XCTAssertTrue(
            found.subtracting(expected).isEmpty,
            "controls without an inventory entry: \(found.subtracting(expected).sorted())",
            file: file, line: line)
    }

    private func perform(
        _ records: [String: SettingsControlRecord], _ id: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let record = records[id] else { return XCTFail("\(id) not shown", file: file, line: line) }
        record.perform()
    }

    func testWelcomePageOffersOnlyWeiterAndItAdvances() async {
        let fixture = OnboardingFixture(step: .welcome)
        let records = await controls(fixture)
        assertExactly(records, ["onboarding.next"])
        perform(records, "onboarding.next")
        XCTAssertEqual(fixture.setup.step, .tools)
        XCTAssertEqual(fixture.integration.calls, [], "the welcome page decides nothing")
    }

    func testToolsPageControlsAndTheirEffects() async {
        let fixture = OnboardingFixture(step: .tools)
        let records = await controls(fixture)
        assertExactly(
            records,
            [
                "onboarding.back", "onboarding.next", "onboarding.integrationConsent",
                "onboarding.openProviders",
            ])
        guard case .toggle? = records["onboarding.integrationConsent"]?.kind else {
            return XCTFail("consent must be a toggle")
        }
        XCTAssertTrue(fixture.setup.state.integrationConsent, "on by default")
        perform(records, "onboarding.integrationConsent")
        XCTAssertFalse(fixture.setup.state.integrationConsent)

        perform(records, "onboarding.openProviders")
        XCTAssertEqual(fixture.spy.panes, [.providers])

        perform(records, "onboarding.back")
        XCTAssertEqual(fixture.setup.step, .welcome)
        XCTAssertEqual(fixture.integration.calls, [], "nothing is written before leaving the page")
    }

    func testLeavingTheToolsPageAppliesTheConsent() async {
        let fixture = OnboardingFixture(step: .tools)
        let records = await controls(fixture)
        perform(records, "onboarding.next")
        XCTAssertEqual(fixture.integration.calls, ["install"])
        XCTAssertEqual(fixture.setup.step, .features)
    }

    func testFeaturesPageControlsAndTheirEffects() async {
        let fixture = OnboardingFixture(step: .features)
        let records = await controls(fixture)
        assertExactly(
            records,
            [
                "onboarding.back", "onboarding.finish", "onboarding.requestAccessibility",
                "onboarding.openAutomation", "onboarding.requestScreenRecording",
                "onboarding.startAtLogin", "onboarding.signalPresentation",
            ])
        perform(records, "onboarding.requestAccessibility")
        perform(records, "onboarding.openAutomation")
        perform(records, "onboarding.requestScreenRecording")
        XCTAssertEqual(
            fixture.spy.calls,
            ["requestAccessibility", "openAutomationSettings", "requestScreenRecording"])

        perform(records, "onboarding.startAtLogin")
        XCTAssertEqual(fixture.loginItem.setCalls, [true])
        XCTAssertEqual(fixture.model.loginStart.state, .enabled)

        XCTAssertEqual(fixture.model.signalPresentation, .dot)
        perform(records, "onboarding.signalPresentation")
        XCTAssertEqual(fixture.model.signalPresentation, .symbol)

        perform(records, "onboarding.finish")
        XCTAssertEqual(fixture.spy.completed, 1)
        XCTAssertTrue(fixture.store.onboardingCompleted)
    }

    /// macOS cannot revoke a permission on request, so a granted one keeps a
    /// button that opens its System Settings pane: every permission stays
    /// changeable from the setup.
    func testGrantedPermissionsKeepAButtonThatOpensTheirPane() async {
        let fixture = OnboardingFixture(step: .features, axGranted: true, screenGranted: true)
        let records = await controls(fixture)
        assertExactly(
            records,
            [
                "onboarding.back", "onboarding.finish", "onboarding.openAccessibility",
                "onboarding.openAutomation", "onboarding.openScreenRecording",
                "onboarding.startAtLogin", "onboarding.signalPresentation",
            ])
        perform(records, "onboarding.openAccessibility")
        perform(records, "onboarding.openScreenRecording")
        perform(records, "onboarding.openAutomation")
        XCTAssertEqual(
            fixture.spy.calls,
            [
                "openAccessibilitySettings", "openScreenRecordingSettings", "openAutomationSettings",
            ])
    }

    func testLoginItemAwaitingApprovalOffersTheSystemSettings() async {
        let fixture = OnboardingFixture(step: .features, login: .requiresApproval)
        let records = await controls(fixture)
        perform(records, "onboarding.approveLoginItem")
        XCTAssertEqual(fixture.spy.calls, ["openLoginItemSettings"])
    }

    func testFailedSelfTestOffersRerunAndSettingsAndNeverFinishesAsSuccess() async {
        let fixture = OnboardingFixture(step: .features, selfTestPasses: false)
        let records = await controls(fixture)
        guard case .failed = fixture.setup.selfTest else {
            return XCTFail("expected a visible failure, got \(fixture.setup.selfTest)")
        }
        XCTAssertNotNil(records["onboarding.rerunSelfTest"])
        perform(records, "onboarding.openSettingsAfterFailure")
        XCTAssertEqual(fixture.spy.panes, [.providers])
        perform(records, "onboarding.finish")
        XCTAssertEqual(fixture.spy.completed, 1, "a failed test never traps the user in setup")
    }

    func testRerunSelfTestRunsTheSelfTestAgain() async throws {
        let fixture = OnboardingFixture(step: .features, selfTestPasses: false)
        let records = await controls(fixture)
        guard case .failed = fixture.setup.selfTest else {
            return XCTFail("expected the first run to fail, got \(fixture.setup.selfTest)")
        }
        var states: [OnboardingSelfTestSummary] = []
        let subscription = fixture.setup.$selfTest.dropFirst().sink { states.append($0) }
        defer { subscription.cancel() }

        perform(records, "onboarding.rerunSelfTest")
        let deadline = Date().addingTimeInterval(5)
        while states.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(states.first, .running, "the self-test starts again")
        guard case .failed? = states.last else {
            return XCTFail("the second run reports its result, got \(states)")
        }
        XCTAssertEqual(states.filter { $0 == .running }.count, 1, "exactly one more run")
    }

    func testDeclinedIntegrationOffersTheSettingsLink() async {
        let fixture = OnboardingFixture(step: .features)
        fixture.setup.setIntegrationConsent(false)
        let records = await controls(fixture)
        XCTAssertEqual(fixture.setup.selfTest, .integrationDeclined)
        perform(records, "onboarding.openSettingsAfterDecline")
        XCTAssertEqual(fixture.spy.panes, [.privacy])
    }

    // MARK: Source rules

    private func lines(_ file: String) throws -> [String] {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AppKitUI")
        return try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
    }

    /// The setup uses the settings' controls, the central font helper and the
    /// shared glass: no plain Button/Toggle/Picker/Link, no ad-hoc system
    /// fonts, no private palette and no surface built by hand. Dark comes from
    /// `GlassWindow.configure` on the window (operator decision 2026-10-03),
    /// so `preferredColorScheme` stays forbidden here.
    func testOnboardingViewUsesOnlySharedControlsFontsAndColours() throws {
        let rawControl = try NSRegularExpression(
            pattern: #"(?<![A-Za-z])(Button|Toggle|Picker|Link)\s*[\(\{]"#)
        let forbidden = [
            ".font(.system(", "GlassPalette", ".preferredColorScheme",
            "Color.black", "Color(white:", "Capsule().stroke",
        ]
        var violations: [String] = []
        for file in ["OnboardingView.swift", "OnboardingWindowController.swift"] {
            for (index, line) in try lines(file).enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                if rawControl.firstMatch(in: line, range: range) != nil {
                    violations.append("\(file):\(index + 1) plain control")
                }
                for token in forbidden where line.contains(token) {
                    violations.append("\(file):\(index + 1) \(token)")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, violations.joined(separator: "\n"))
    }

    func testOnboardingTextOffersNoRepairOrDiagnose() throws {
        for line in try lines("OnboardingView.swift") {
            XCTAssertFalse(line.contains("eparier") || line.contains("Diagnose"), line)
        }
    }

    /// Dead keys of the old wizard are gone, every key the view uses exists.
    func testLocalizableStringsHoldExactlyTheKeysTheViewUses() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AppKitUI")
        let key = try NSRegularExpression(pattern: #"t\(\s*"(onboarding\.[A-Za-z.]+)""#)
        // Match across the whole file, not per line: swift-format may wrap a
        // `t("key", ...)` call so that `t(` and the key sit on different lines.
        let source = try lines("OnboardingView.swift").joined(separator: "\n")
        let used = Set(
            key.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
                Range($0.range(at: 1), in: source).map { String(source[$0]) }
            } + ["onboarding.window.title"])
        for lang in ["de", "Base"] {
            let strings = try String(
                contentsOf: sources.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings"),
                encoding: .utf8)
            let defined = Set(
                strings.components(separatedBy: .newlines).compactMap { line -> String? in
                    guard line.hasPrefix("\"onboarding.") else { return nil }
                    return line.split(separator: "\"").first.map(String.init)
                })
            XCTAssertEqual(used.subtracting(defined), [], "\(lang): keys used but not defined")
            XCTAssertEqual(defined.subtracting(used), [], "\(lang): dead onboarding keys")
        }
    }
}
