import Carbon.HIToolbox
import Foundation
import UIModel

/// Registers a system-wide hotkey via the Carbon Event Manager. Unlike an
/// NSEvent global monitor this needs NO Accessibility permission and fires
/// while the accessory app is not frontmost, consuming the chord.
/// The Carbon event handler is installed once; only the hotkey registration
/// changes on rebind, so re-registering can never stack handlers.
final class GlobalHotkey {
    private var hotKeyRef: EventHotKeyRef?
    private(set) var eventHandlerRef: EventHandlerRef?
    let handler: () -> Void
    private let hotKeyID: EventHotKeyID
    private(set) var isRegistered = false
    private(set) var lastRegistrationResult: HotkeyRegistrationResult = .unavailable
    private(set) var currentConfig: HotkeyConfig?

    /// nil config = start unregistered (hotkey disabled in settings).
    init(identifier: UInt32 = 1, config: HotkeyConfig?, handler: @escaping () -> Void) {
        self.handler = handler
        self.hotKeyID = EventHotKeyID(signature: OSType(0x4149_4D31), id: identifier)  // 'AIM1'
        installHandler()
        if let config { lastRegistrationResult = register(config: config) }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }

    @discardableResult
    func rebind(to config: HotkeyConfig) -> HotkeyRegistrationResult {
        let previous = currentConfig
        unregister()
        let requested = register(config: config)
        guard requested != .success else { return .success }
        if let previous { _ = register(config: previous) }
        lastRegistrationResult = requested
        return requested
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        isRegistered = false
        currentConfig = nil
        lastRegistrationResult = .unavailable
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
                var pressedID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &pressedID)
                guard status == noErr,
                    pressedID.signature == owner.hotKeyID.signature,
                    pressedID.id == owner.hotKeyID.id
                else { return OSStatus(eventNotHandledErr) }
                // Carbon dispatches on the main run loop, so touching AppKit here is safe.
                owner.handler()
                return noErr
            }, 1, &eventType, selfPtr, &eventHandlerRef)
    }

    private func register(config: HotkeyConfig) -> HotkeyRegistrationResult {
        let status = RegisterEventHotKey(
            config.keyCode, config.carbonModifiers, hotKeyID,
            GetEventDispatcherTarget(), 0, &hotKeyRef)
        isRegistered = (status == noErr)
        currentConfig = isRegistered ? config : nil
        let result: HotkeyRegistrationResult
        if status == noErr {
            result = .success
        } else if status == OSStatus(eventHotKeyExistsErr) {
            result = .conflict
        } else {
            result = .unavailable
        }
        lastRegistrationResult = result
        return result
    }
}
