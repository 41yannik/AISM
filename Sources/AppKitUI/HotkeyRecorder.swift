import AppKit
import Combine
import UIModel

/// Captures the next keystroke as a hotkey chord: a local event monitor sees
/// every keyDown of the app while armed and swallows it. AppKit-only shell
/// around the pure `HotkeyConfig.capturedSpec`, which decides what a valid
/// chord is.
///
/// Teardown is four-way on purpose. Escape cancels, the page's `onDisappear`
/// cancels, and the window's `willClose` and `didResignKey` cancel: the settings window is
/// reused rather than released, so waiting for deinit would leak the monitor
/// into a state where every keypress in the app silently disappears.
@MainActor
final class HotkeyRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    /// German hint while a rejected chord keeps the recorder armed.
    @Published private(set) var captureHint: String?

    private var monitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    private var onCapture: ((String) -> Void)?
    private var onCancel: (() -> Void)?

    /// Nonisolated so the view can create the recorder in a stored-property
    /// default; every mutation still happens on the main actor.
    nonisolated init() {}

    /// Arms the recorder. Exactly one of `onCapture`/`onCancel` fires per
    /// `begin`, on the main actor. `window` is the window whose closing must
    /// cancel the recording (the settings window at call time).
    func begin(
        in window: NSWindow?,
        onCapture: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        guard !isRecording else { return }
        isRecording = true
        captureHint = nil
        self.onCapture = onCapture
        self.onCancel = onCancel
        if let window {
            // Closing the window, or leaving it for another app, ends the
            // capture: otherwise the global hotkey stays suspended while the
            // user works elsewhere.
            windowObservers = [
                NSWindow.willCloseNotification,
                NSWindow.didResignKeyNotification,
            ].map { name in
                NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.cancel() }
                }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            self.handle(event)
            // Swallow every keypress while armed; nothing below the recorder
            // should react to a chord that was meant for it.
            return nil
        }
    }

    func cancel() {
        guard isRecording else { return }
        let onCancel = self.onCancel
        end()
        onCancel?()
    }

    private func handle(_ event: NSEvent) {
        if PanelController.isEscape(keyCode: event.keyCode) {
            cancel()
            return
        }
        let flags = event.modifierFlags
        switch HotkeyConfig.capturedSpec(
            keyCode: event.keyCode,
            command: flags.contains(.command),
            option: flags.contains(.option),
            shift: flags.contains(.shift),
            control: flags.contains(.control))
        {
        case .failure(let error):
            captureHint = error.message
        case .success(let spec):
            let onCapture = self.onCapture
            end()
            onCapture?(spec)
        }
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        onCapture = nil
        onCancel = nil
        captureHint = nil
        isRecording = false
    }
}
