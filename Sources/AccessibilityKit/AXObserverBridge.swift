import ApplicationServices
import AppKit
import Foundation

/// Event-driven resolution triggers (review 10.5): AXObserver notifications
/// per host plus app activation; bursts are debounced. Full rescans stay a
/// slow reconciliation concern of the caller.
@MainActor
public final class AXObserverBridge {
    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private var debounce: Task<Void, Never>?
    private let onResolveNeeded: () -> Void
    private let hostBundleIDs: [String]

    public init(hostBundleIDs: [String], onResolveNeeded: @escaping () -> Void) {
        self.hostBundleIDs = hostBundleIDs
        self.onResolveNeeded = onResolveNeeded
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ] {
            workspaceTokens.append(
                center.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.attachToRunningHosts()
                        self?.fire()
                    }
                })
        }
        attachToRunningHosts()
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { center.removeObserver(token) }
        // CFRunLoopAddSource retains the source independently of our strong
        // reference to the AXObserver, so releasing the observer alone leaks
        // the source. Detach every source before the dictionary drops.
        for observer in observers.values { detachSource(observer) }
    }

    public func attachToRunningHosts() {
        guard AXIsProcessTrusted() else { return }
        let runningPIDs = hostBundleIDs.flatMap { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .map(\.processIdentifier)
        }
        // Drop observers for gone processes, attach to new ones. Remove the
        // run-loop source first (see detachSource) so a quit host does not
        // leave a stale source registered on the main run loop forever.
        for pid in observers.keys where !runningPIDs.contains(pid) {
            if let observer = observers[pid] { detachSource(observer) }
            observers[pid] = nil
        }
        for pid in runningPIDs where observers[pid] == nil {
            attach(to: pid)
        }
    }

    public func detachAll() {
        for observer in observers.values { detachSource(observer) }
        observers.removeAll()
    }

    /// nonisolated: only C run-loop calls, no actor state, so it is callable
    /// from the nonisolated deinit as well as the MainActor attach path. CFRunLoop
    /// operations are thread-safe.
    private nonisolated func detachSource(_ observer: AXObserver) {
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func attach(to pid: pid_t) {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let bridge = Unmanaged<AXObserverBridge>.fromOpaque(refcon).takeUnretainedValue()
            // AXObserver callbacks arrive on the run loop we schedule below (main).
            MainActor.assumeIsolated { bridge.fire() }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in [
            kAXWindowCreatedNotification,
            kAXUIElementDestroyedNotification,
            kAXFocusedWindowChangedNotification,
        ] {
            AXObserverAddNotification(observer, app, notification as CFString, refcon)
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    /// Debounce bursts (a window drag emits dozens of notifications).
    private func fire() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self?.onResolveNeeded()
        }
    }
}
