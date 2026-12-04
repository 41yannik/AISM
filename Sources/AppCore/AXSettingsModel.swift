import Foundation
import Combine
import AdapterCore

/// Observable wrapper around the pure AXOnboardingModel; the AppKit layer
/// injects the real trust check and reacts to changes (start/stop resolving,
/// refresh panel hint) without an app restart.
@MainActor
public final class AXSettingsModel: ObservableObject {
    @Published public private(set) var state: AXTrustState = .unknown

    private var model = AXOnboardingModel()
    private let isTrusted: () -> Bool
    private let onTrustChanged: () -> Void

    public init(isTrusted: @escaping () -> Bool, onTrustChanged: @escaping () -> Void) {
        self.isTrusted = isTrusted
        self.onTrustChanged = onTrustChanged
    }

    public var shouldPoll: Bool { model.shouldPoll }

    @discardableResult
    public func poll(notify: Bool = true) -> Bool {
        let changed = model.update(trusted: isTrusted())
        if changed {
            state = model.state
            if notify { onTrustChanged() }
        }
        return changed
    }
}
