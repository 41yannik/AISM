import XCTest
import InstallerKit
import UIModel
@testable import AppCore

@MainActor
final class HotkeySettingsModelTests: XCTestCase {

    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    final class FakeLoginItem: LoginItemControlling {
        var state: LoginStartState = .disabled
        func currentState() -> LoginStartState { state }
        func setEnabled(_ on: Bool) throws { state = on ? .enabled : .disabled }
    }

    var directory: URL!
    var settingsURL: URL!
    /// A REAL executable in the temp directory. The integration check probes
    /// the filesystem, so a fictional path would legitimately report
    /// `.brokenTarget` and hide what these tests are about.
    var relayExecutableURL: URL!
    var relayCommand: String { "\(relayExecutableURL.path) relay" }
    var hotkeyChanges: [HotkeyConfig?] = []
    var hotkeyRegistrationResult: HotkeyRegistrationResult = .success

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settingsmodel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
        relayExecutableURL = directory.appendingPathComponent("AISessionMonitor")
        try Data("#!/bin/sh\n".utf8).write(to: relayExecutableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: relayExecutableURL.path)
        hotkeyChanges = []
        hotkeyRegistrationResult = .success
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func makeModel(backing: MemoryKeyValueStore = MemoryKeyValueStore()) -> SettingsModel {
        SettingsModel(
            settingsURL: settingsURL,
            providerHomeURL: directory,
            relayInvocation: RelayInvocation.parsingLegacyCommand(relayCommand)
                ?? RelayInvocation(executable: relayCommand),
            settingsStore: SettingsStore(backing: backing),
            loginStart: LoginStartModel(control: FakeLoginItem()),
            onHotkeyChanged: { [weak self] config in
                self?.hotkeyChanges.append(config)
                return self?.hotkeyRegistrationResult ?? .conflict
            })
    }

    // MARK: Hotkey

    func testValidHotkeySpecPersistsAndNotifies() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        model.applyHotkeySpec("cmd+shift+k")
        XCTAssertEqual(model.hotkeyDisplay, "⇧⌘K")
        XCTAssertNil(model.hotkeyError)
        XCTAssertEqual(SettingsStore(backing: backing).hotkeySpec, "cmd+shift+k")
        XCTAssertEqual(hotkeyChanges, [try? HotkeyConfig.parse("cmd+shift+k")])
    }

    func testInvalidHotkeySpecKeepsOldValueAndReportsError() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        model.applyHotkeySpec("m")  // no modifier
        XCTAssertNotNil(model.hotkeyError)
        XCTAssertNil(SettingsStore(backing: backing).hotkeySpec)
        XCTAssertTrue(hotkeyChanges.isEmpty)
        XCTAssertEqual(model.hotkeyDisplay, HotkeyConfig.defaultToggle.display)
    }

    func testConflictingHotkeyKeepsOldStoredValueAndDisplay() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        hotkeyRegistrationResult = .conflict

        model.applyHotkeySpec("cmd+shift+k")

        XCTAssertEqual(model.hotkeyDisplay, HotkeyConfig.defaultToggle.display)
        XCTAssertNil(SettingsStore(backing: backing).hotkeySpec)
        XCTAssertEqual(model.hotkeyError, "Tastenkombination ist bereits belegt")
    }

    func testDisableHotkeyNotifiesNilAndReenableRestores() throws {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        let parsed = try HotkeyConfig.parse("cmd+shift+k")
        model.applyHotkeySpec("cmd+shift+k")
        model.setHotkeyDisabled(true)
        XCTAssertTrue(model.hotkeyDisabled)
        model.setHotkeyDisabled(false)
        // Full callback sequence: bind, unbind (nil), rebind.
        XCTAssertEqual(hotkeyChanges, [parsed, nil, parsed])
    }

    // MARK: Recorder capture window

    /// While the recorder listens the active chord must not swallow the very
    /// keypress being recorded: suspend releases it, resume restores exactly
    /// the stored binding.
    func testSuspendReleasesAndResumeRestoresTheStoredChord() throws {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        let parsed = try HotkeyConfig.parse("cmd+shift+k")
        model.applyHotkeySpec("cmd+shift+k")
        model.suspendHotkeyForCapture()
        model.resumeHotkeyAfterCapture()
        XCTAssertEqual(hotkeyChanges, [parsed, nil, parsed])
    }

    func testResumeWithoutAStoredChordRestoresTheDefault() {
        let model = makeModel()
        model.suspendHotkeyForCapture()
        model.resumeHotkeyAfterCapture()
        XCTAssertEqual(hotkeyChanges, [nil, HotkeyConfig.defaultToggle])
    }

    /// A disabled hotkey has no registration to release; suspending or
    /// resuming around a capture must stay a no-op, or cancelling a recording
    /// would silently re-register a chord the user disabled.
    func testSuspendAndResumeAreNoOpsWhileDisabled() {
        let model = makeModel()
        model.setHotkeyDisabled(true)
        hotkeyChanges = []
        model.suspendHotkeyForCapture()
        model.resumeHotkeyAfterCapture()
        XCTAssertTrue(hotkeyChanges.isEmpty)
    }

    func testCancelledCaptureClearsTheHintAndRestoresTheChord() {
        let model = makeModel()
        model.applyHotkeySpec("cmd+c")  // leaves a rejection message
        XCTAssertNotNil(model.hotkeyError)
        hotkeyChanges = []

        model.suspendHotkeyForCapture()
        model.cancelHotkeyCapture()

        XCTAssertNil(model.hotkeyError)
        XCTAssertEqual(hotkeyChanges, [nil, HotkeyConfig.defaultToggle])
    }

    // MARK: Reserved chords

    func testReservedSpecIsRejectedWithoutTouchingRegistrationOrStorage() {
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing: backing)
        model.applyHotkeySpec("cmd+c")
        XCTAssertEqual(model.hotkeyError, HotkeyConfig.reservedMessage)
        XCTAssertTrue(hotkeyChanges.isEmpty)
        XCTAssertNil(SettingsStore(backing: backing).hotkeySpec)
        XCTAssertEqual(model.hotkeyDisplay, "⌥⌘M")
    }

    func testPersistedReservedChordShowsTheDefaultAndSaysWhy() {
        let backing = MemoryKeyValueStore()
        SettingsStore(backing: backing).hotkeySpec = "cmd+q"

        let model = makeModel(backing: backing)

        XCTAssertEqual(model.hotkeyDisplay, "⌥⌘M")
        XCTAssertEqual(
            model.hotkeyError,
            "Die gespeicherte Kombination ist reserviert. ⌥⌘M wird verwendet.")
        model.suspendHotkeyForCapture()
        model.resumeHotkeyAfterCapture()
        XCTAssertEqual(
            hotkeyChanges.last, HotkeyConfig.defaultToggle,
            "restoring must never register the reserved chord")
    }

    // MARK: Launch registration

    func testLaunchConflictMarksTheChordInactive() {
        let model = makeModel()

        model.reportRegistration(.conflict)

        XCTAssertEqual(model.hotkeyInactiveReason, "Tastenkombination ist bereits belegt")
        XCTAssertEqual(
            model.hotkeyStatusText,
            "⌥⌘M, nicht aktiv: Tastenkombination ist bereits belegt")
    }

    func testLaunchSuccessShowsTheChordAsLive() {
        let model = makeModel()
        model.reportRegistration(.success)
        XCTAssertNil(model.hotkeyInactiveReason)
        XCTAssertEqual(model.hotkeyStatusText, "⌥⌘M")
    }

    func testSuccessfulRebindClearsTheInactiveState() {
        let model = makeModel()
        model.reportRegistration(.unavailable)

        model.applyHotkeySpec("cmd+shift+k")

        XCTAssertNil(model.hotkeyInactiveReason)
        XCTAssertEqual(model.hotkeyStatusText, "⇧⌘K")
    }

    func testFailedRestoreAfterCaptureMarksTheChordInactive() {
        let model = makeModel()
        model.suspendHotkeyForCapture()
        hotkeyRegistrationResult = .conflict

        model.resumeHotkeyAfterCapture()

        XCTAssertNotNil(model.hotkeyInactiveReason)
        XCTAssertTrue(model.hotkeyStatusText.contains("nicht aktiv"))
    }

    func testDisabledHotkeyIsNeverReportedInactive() {
        let model = makeModel()
        model.reportRegistration(.conflict)
        model.setHotkeyDisabled(true)
        XCTAssertNil(model.hotkeyInactiveReason)
        XCTAssertEqual(model.hotkeyStatusText, "deaktiviert")
    }

}

/// A hotkey that is not actually registered must never be presented as active.
@MainActor
final class HotkeyFailureReportingTests: XCTestCase {

    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    final class FakeLoginItem: LoginItemControlling {
        var state: LoginStartState = .disabled
        func currentState() -> LoginStartState { state }
        func setEnabled(_ on: Bool) throws { state = on ? .enabled : .disabled }
    }

    var directory: URL!
    var results: [HotkeyRegistrationResult] = [.success]

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-hotkey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func makeModel(_ backing: MemoryKeyValueStore = MemoryKeyValueStore())
        -> SettingsModel
    {
        var index = 0
        return SettingsModel(
            settingsURL: directory.appendingPathComponent("settings.json"),
            relayInvocation: RelayInvocation(
                executable:
                    directory
                    .appendingPathComponent("aism").path),
            settingsStore: SettingsStore(backing: backing),
            loginStart: LoginStartModel(control: FakeLoginItem()),
            onHotkeyChanged: { _ in
                defer { index += 1 }
                return self.results[min(index, self.results.count - 1)]
            })
    }

    func testConflictKeepsThePreviousBindingAndReportsIt() {
        results = [.conflict]
        let backing = MemoryKeyValueStore()
        let model = makeModel(backing)
        let before = model.hotkeyDisplay

        model.applyHotkeySpec("cmd+shift+k")

        XCTAssertEqual(model.hotkeyError, "Tastenkombination ist bereits belegt")
        XCTAssertEqual(model.hotkeyDisplay, before, "a rejected chord must not become the display")
        XCTAssertNil(SettingsStore(backing: backing).hotkeySpec, "nor may it be persisted")
    }

    /// "No hotkey object yet" is not something the user can fix by choosing a
    /// different chord, so it must not be reported as a conflict.
    func testUnavailableIsReportedDistinctlyFromConflict() {
        results = [.unavailable]
        let model = makeModel()
        model.applyHotkeySpec("cmd+shift+k")
        XCTAssertEqual(model.hotkeyError, "Hotkey-System ist nicht verfügbar")
        XCTAssertNotEqual(model.hotkeyError, HotkeyRegistrationResult.conflict.message)
    }

    /// Storing a chord while the hotkey is off skips registration, so it is
    /// unvalidated until the user switches it on. Saying nothing there is what
    /// let a later enable fail silently.
    func testSpecStoredWhileDisabledIsMarkedUnvalidatedAndCheckedOnEnable() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        store.hotkeyDisabled = true
        results = [.conflict]
        let model = makeModel(backing)

        model.applyHotkeySpec("cmd+shift+k")
        XCTAssertEqual(model.hotkeyError, "Wird beim Aktivieren geprüft")
        XCTAssertEqual(store.hotkeySpec, "cmd+shift+k")

        model.setHotkeyDisabled(false)
        XCTAssertEqual(model.hotkeyError, "Tastenkombination ist bereits belegt")
        XCTAssertTrue(model.hotkeyDisabled, "a failed enable must not claim to be on")
    }
}
