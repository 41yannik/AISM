import Foundation
import Combine
import UIModel

/// System boundary for the login item. The production adapter wraps
/// SMAppService.mainApp (AppKitUI); tests inject a fake.
public protocol LoginItemControlling: AnyObject {
    func currentState() -> LoginStartState
    func setEnabled(_ on: Bool) throws
}

/// All login-start decision logic, fully testable without ServiceManagement.
/// The state is re-read from the backing after every toggle because macOS may
/// answer a register() with requiresApproval instead of enabled.
@MainActor
public final class LoginStartModel: ObservableObject {
    @Published public private(set) var state: LoginStartState
    @Published public private(set) var lastError: String?

    private let control: LoginItemControlling

    public init(control: LoginItemControlling) {
        self.control = control
        self.state = control.currentState()
    }

    public func refresh() {
        state = control.currentState()
    }

    /// Finishing onboarding never registers or unregisters the login item:
    /// the onboarding's own toggle is the only switch, so a user who left it
    /// off, or turned it off in Settings and re-ran onboarding, stays off.
    /// The state is re-read so Settings does not keep a stale value.
    public func onboardingDidComplete() {
        refresh()
    }

    public func setEnabled(_ on: Bool) {
        lastError = nil
        do {
            try control.setEnabled(on)
        } catch {
            lastError = "Login-Start konnte nicht geändert werden: \(error.localizedDescription)"
        }
        refresh()
    }
}
