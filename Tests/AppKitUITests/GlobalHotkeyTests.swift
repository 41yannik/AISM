import XCTest
import AppKit
import Carbon.HIToolbox
import UIModel
@testable import AppKitUI

/// Exercises the real Carbon registration in the test process. The chords are
/// deliberately unusual (all four modifiers plus F17/F18/F19), so they cannot
/// collide with the installed app's ⌥⌘M or a common system shortcut. Carbon
/// only reports `eventHotKeyExistsErr` for a chord this same process holds,
/// which is exactly what the conflict tests set up.
@MainActor
final class GlobalHotkeyTests: XCTestCase {
    private static let allModifiers = UInt32(cmdKey | shiftKey | optionKey | controlKey)
    private let chordA = HotkeyConfig(
        keyCode: UInt32(kVK_F17), carbonModifiers: allModifiers, display: "⌃⌥⇧⌘F17")
    private let chordB = HotkeyConfig(
        keyCode: UInt32(kVK_F18), carbonModifiers: allModifiers, display: "⌃⌥⇧⌘F18")
    private let chordC = HotkeyConfig(
        keyCode: UInt32(kVK_F19), carbonModifiers: allModifiers, display: "⌃⌥⇧⌘F19")
    private static let probeSignature = OSType(0x4149_5450)  // 'AITP'

    override func setUpWithError() throws {
        _ = NSApplication.shared
        // A sandbox or a headless runner may refuse hotkeys outright. Say so
        // instead of letting every assertion below pass or fail for that.
        let status = probeRegister(chordA)
        guard status == noErr else {
            throw XCTSkip("RegisterEventHotKey refused in this process: OSStatus \(status)")
        }
    }

    func testRegistersAtInitAndHoldsTheChord() {
        let hotkey = GlobalHotkey(identifier: 201, config: chordA, handler: {})
        XCTAssertEqual(hotkey.lastRegistrationResult, .success)
        XCTAssertTrue(hotkey.isRegistered)
        XCTAssertEqual(hotkey.currentConfig, chordA)
        XCTAssertNotNil(hotkey.eventHandlerRef)
        // The chord is really taken: a second registration is refused.
        XCTAssertEqual(probeRegister(chordA), OSStatus(eventHotKeyExistsErr))
    }

    func testNilConfigStartsUnregisteredWithTheHandlerInstalled() {
        let hotkey = GlobalHotkey(identifier: 202, config: nil, handler: {})
        XCTAssertFalse(hotkey.isRegistered)
        XCTAssertNil(hotkey.currentConfig)
        XCTAssertEqual(hotkey.lastRegistrationResult, .unavailable)
        XCTAssertNotNil(hotkey.eventHandlerRef)
    }

    func testRebindToAnOccupiedChordReportsConflictAndKeepsThePreviousOne() {
        let holder = GlobalHotkey(identifier: 203, config: chordA, handler: {})
        let hotkey = GlobalHotkey(identifier: 204, config: chordB, handler: {})
        XCTAssertEqual(holder.lastRegistrationResult, .success)
        XCTAssertEqual(hotkey.lastRegistrationResult, .success)

        XCTAssertEqual(hotkey.rebind(to: chordA), .conflict)
        XCTAssertEqual(hotkey.lastRegistrationResult, .conflict)
        XCTAssertTrue(hotkey.isRegistered)
        XCTAssertEqual(hotkey.currentConfig, chordB)
        // The fallback really re-registered chord B rather than only
        // remembering it.
        XCTAssertEqual(probeRegister(chordB), OSStatus(eventHotKeyExistsErr))
        // And the holder is untouched.
        XCTAssertEqual(holder.currentConfig, chordA)
        XCTAssertEqual(probeRegister(chordA), OSStatus(eventHotKeyExistsErr))
    }

    func testRebindToAFreeChordReleasesTheOldOne() {
        let hotkey = GlobalHotkey(identifier: 205, config: chordB, handler: {})
        XCTAssertEqual(hotkey.rebind(to: chordC), .success)
        XCTAssertEqual(hotkey.currentConfig, chordC)
        XCTAssertTrue(hotkey.isRegistered)
        XCTAssertEqual(probeRegister(chordB), noErr)
        XCTAssertEqual(probeRegister(chordC), OSStatus(eventHotKeyExistsErr))
    }

    func testUnregisterReleasesTheChord() {
        let hotkey = GlobalHotkey(identifier: 206, config: chordB, handler: {})
        XCTAssertEqual(probeRegister(chordB), OSStatus(eventHotKeyExistsErr))
        hotkey.unregister()
        XCTAssertFalse(hotkey.isRegistered)
        XCTAssertNil(hotkey.currentConfig)
        XCTAssertEqual(hotkey.lastRegistrationResult, .unavailable)
        XCTAssertEqual(probeRegister(chordB), noErr)
    }

    func testHandlerIsInstalledOnceAcrossRebindsAndFiresOncePerPress() {
        let holder = GlobalHotkey(identifier: 207, config: chordA, handler: {})
        var fired = 0
        let hotkey = GlobalHotkey(identifier: 208, config: chordB, handler: { fired += 1 })
        let installed = hotkey.eventHandlerRef
        XCTAssertNotNil(installed)

        _ = hotkey.rebind(to: chordC)
        _ = hotkey.rebind(to: chordA)  // conflict, falls back to C
        hotkey.unregister()
        _ = hotkey.rebind(to: chordB)
        XCTAssertEqual(hotkey.eventHandlerRef, installed)

        XCTAssertEqual(sendHotKeyPressed(id: 208), noErr)
        XCTAssertEqual(fired, 1, "a stacked handler would fire more than once")
        // Another identifier's press is not ours.
        XCTAssertEqual(sendHotKeyPressed(id: 9_999), OSStatus(eventNotHandledErr))
        XCTAssertEqual(fired, 1)
        withExtendedLifetime(holder) {}
    }

    /// The real wiring: the app's hotkey handler toggles the current panel.
    func testHotkeyPressTogglesThePanel() throws {
        let positionURL = temporaryPositionURL()
        let panel = makeFixturePanelController(positionURL: positionURL)
        defer {
            panel.hide()
            try? FileManager.default.removeItem(at: positionURL)
        }
        let hotkey = GlobalHotkey(
            identifier: 209, config: nil,
            handler: AppDelegate.panelToggle { panel })

        XCTAssertFalse(panel.isShown)
        XCTAssertEqual(sendHotKeyPressed(id: 209), noErr)
        XCTAssertTrue(panel.isShown)
        XCTAssertTrue(panel.panel.isVisible)
        XCTAssertEqual(sendHotKeyPressed(id: 209), noErr)
        XCTAssertFalse(panel.isShown)
        XCTAssertFalse(panel.panel.isVisible)
        withExtendedLifetime(hotkey) {}
    }

    func testPanelToggleWithoutAPanelIsANoOp() {
        var asked = 0
        AppDelegate.panelToggle {
            asked += 1; return nil
        }()
        XCTAssertEqual(asked, 1)
    }

    // MARK: Helpers

    /// Registers and immediately releases `config` under a probe identity;
    /// returns Carbon's verdict.
    private func probeRegister(_ config: HotkeyConfig) -> OSStatus {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            config.keyCode, config.carbonModifiers,
            EventHotKeyID(signature: Self.probeSignature, id: 1),
            GetEventDispatcherTarget(), 0, &ref)
        if status == noErr, let ref { UnregisterEventHotKey(ref) }
        return status
    }

    /// Delivers a synthetic hotkey-pressed event carrying `id` to the event
    /// dispatcher, the target `GlobalHotkey` installs its handler on.
    private func sendHotKeyPressed(id: UInt32) -> OSStatus {
        var event: EventRef?
        var status = CreateEvent(
            nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
            0, EventAttributes(kEventAttributeNone), &event)
        guard status == noErr, let event else { return status }
        defer { ReleaseEvent(event) }
        var hotKeyID = EventHotKeyID(signature: OSType(0x4149_4D31), id: id)  // 'AIM1'
        status = SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &hotKeyID)
        guard status == noErr else { return status }
        return SendEventToEventTarget(event, GetEventDispatcherTarget())
    }
}
