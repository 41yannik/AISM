import Foundation
import ServiceManagement
import AppCore
import UIModel

/// Thin glue over SMAppService.mainApp. Requires a stable bundle identifier
/// and a signed bundle; the bare dev binary degrades to notSupported so the
/// settings UI can disable the toggle instead of crashing.
final class SMAppServiceLoginItem: LoginItemControlling {

    func currentState() -> LoginStartState {
        guard Bundle.main.bundleIdentifier != nil else { return .notSupported }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
    }

    func setEnabled(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// The control a development or test instance gets: the login item is
/// `.notSupported`, so Settings disables the toggle, and a request to change
/// it is refused instead of touching the installed app's registration.
final class UnsupportedLoginItem: LoginItemControlling {
    struct Unsupported: LocalizedError {
        var errorDescription: String? { "login item not available in this environment" }
    }

    func currentState() -> LoginStartState { .notSupported }

    func setEnabled(_ on: Bool) throws { throw Unsupported() }
}
