import Foundation
import Combine
import UIModel

public struct OnboardingIntegrationResult: Equatable, Sendable {
    /// False only when the answer could not be recorded in a way that keeps
    /// it: setup must not carry on as if it had been.
    public var canContinue: Bool
    /// A user-facing failure to show, even when setup may carry on.
    public var warning: String?

    public init(canContinue: Bool = true, warning: String? = nil) {
        self.canContinue = canContinue
        self.warning = warning
    }
}

/// The existing global integration control, as setup sees it. Production wires
/// `SettingsModelOnboardingIntegration`; tests inject a spy.
@MainActor
public protocol OnboardingIntegrationControlling: AnyObject {
    func install() -> OnboardingIntegrationResult
    func decline() -> OnboardingIntegrationResult
}

/// Install = "Installieren" / Datenschutz control; decline = "Entfernen" plus
/// the standing opt-out. `reconcileProviders` also sets up the other detected
/// tools (the unattended path is held back until setup is finished).
@MainActor
public final class SettingsModelOnboardingIntegration: OnboardingIntegrationControlling {
    private let model: SettingsModel
    private let reconcileProviders: @MainActor () -> Void

    public init(model: SettingsModel, reconcileProviders: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.reconcileProviders = reconcileProviders
    }

    public func install() -> OnboardingIntegrationResult {
        model.installHooks()
        reconcileProviders()
        return OnboardingIntegrationResult(warning: failureText)
    }

    public func decline() -> OnboardingIntegrationResult {
        let recorded = model.declineIntegration()
        return OnboardingIntegrationResult(canContinue: recorded, warning: failureText)
    }

    private var failureText: String? {
        if case .failure(let text) = model.actionResult { return text }
        return nil
    }
}

/// First-run setup coordinator: three pages, consent-gated integration,
/// non-blocking self-test. Persists only the current page and, at the end,
/// `onboardingCompleted`; permissions and preferences are not stored here,
/// the settings stay their single source of truth.
@MainActor
public final class OnboardingSetupModel: ObservableObject {
    @Published public private(set) var state: OnboardingState
    @Published public private(set) var selfTest: OnboardingSelfTestSummary = .notRun
    /// Failure text from the last install or removal, shown on the tools page.
    @Published public private(set) var integrationWarning: String?

    private let settingsStore: SettingsStore
    private let selfTestService: any OnboardingSelfTesting
    private let integration: any OnboardingIntegrationControlling
    private var lastAppliedConsent: Bool?

    public init(
        settingsStore: SettingsStore,
        selfTestService: any OnboardingSelfTesting,
        integration: any OnboardingIntegrationControlling
    ) {
        self.settingsStore = settingsStore
        self.selfTestService = selfTestService
        self.integration = integration
        let consent = !settingsStore.providerSetupOptedOut
        let step = settingsStore.onboardingSetupStep
        state = OnboardingState(step: step, integrationConsent: consent)
        // Anyone who already answered (completed setup earlier, or closed the
        // window on the last page) has their current state applied: re-running
        // the introduction changes nothing unless the answer is changed.
        lastAppliedConsent =
            (settingsStore.onboardingCompleted || step == .features)
            ? consent : nil
    }

    public var step: OnboardingStep { state.step }
    public var isRunningSelfTest: Bool { selfTest == .running }

    public func setIntegrationConsent(_ consent: Bool) {
        state.integrationConsent = consent
    }

    /// Moves forward. Leaving the tools page applies the consent: install on
    /// yes, standing opt-out on no. Nothing is written before that moment.
    public func advance() {
        guard state.canAdvance, let next = state.step.next else { return }
        if state.step == .tools, !applyConsent() { return }
        state.step = next
        settingsStore.onboardingSetupStep = next
    }

    public func goBack() {
        guard let previous = state.step.previous else { return }
        state.step = previous
        settingsStore.onboardingSetupStep = previous
        if selfTest != .running { selfTest = .notRun }
    }

    /// Runs the local check. Skipped (as a warning, not a pass) when the
    /// integration was declined, because no status can arrive then.
    public func runSelfTest() async {
        guard selfTest != .running else { return }
        guard state.integrationConsent else {
            selfTest = .integrationDeclined
            return
        }
        selfTest = .running
        let report = await selfTestService.run()
        selfTest = .from(report)
    }

    /// Completing never depends on the self-test: a failure stays visible as a
    /// warning on the page and in the health banner instead of trapping the
    /// user in setup.
    @discardableResult
    public func finish() -> Bool {
        guard state.canFinish, !isRunningSelfTest else { return false }
        settingsStore.onboardingCompleted = true
        settingsStore.onboardingSetupStep = .features
        return true
    }

    private func applyConsent() -> Bool {
        guard let consent = state.consentToApply(lastApplied: lastAppliedConsent) else {
            return true
        }
        let result = consent ? integration.install() : integration.decline()
        integrationWarning = result.warning
        guard result.canContinue else { return false }
        // Only a clean result counts as applied. After a failed install the
        // next Weiter (or Back, then Weiter) tries again instead of treating
        // the answer as settled.
        if result.warning == nil { lastAppliedConsent = consent }
        selfTest = .notRun
        return true
    }
}
