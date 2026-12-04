import AppKit
import Foundation
import ServerHost

/// Forwards the sleep/wake notifications only AppKit can see into the host's
/// lifecycle driver.
///
/// It used to own a LifecycleDriver and a 30 s timer of its own, duplicating
/// what `aism serve` did separately. Both now live in `RunningServer.pumps`,
/// so this is pure AppKit glue again.
@MainActor
final class LifecycleObserver {
    private var observers: [NSObjectProtocol] = []

    /// - Parameter onWake: runs after the lifecycle driver has been told about
    ///   the wake. Used to re-check the integration, because the app bundle may
    ///   have been replaced while the machine slept.
    init(server: RunningServer, onWake: @escaping () -> Void = {}) {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(
            center.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
            ) { _ in
                Task { await server.systemEvent(.willSleep) }
            })
        observers.append(
            center.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    Task { await server.systemEvent(.didWake) }
                    onWake()
                }
            })
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
    }
}
