import AppKit
import SwiftUI
import AdapterCore
import DomainCore
import InstallerKit
import UIModel
@testable import AppCore
@testable import AppKitUI

/// Everything one onboarding page needs, on throwaway state: nothing here
/// touches the real provider configuration, defaults or login item.
@MainActor
final class OnboardingFixture {
    final class Integration: OnboardingIntegrationControlling {
        var calls: [String] = []
        func install() -> OnboardingIntegrationResult { calls.append("install"); return .init() }
        func decline() -> OnboardingIntegrationResult { calls.append("decline"); return .init() }
    }

    final class SelfTest: OnboardingSelfTesting, @unchecked Sendable {
        let passed: Bool
        init(passed: Bool) { self.passed = passed }
        func run() async -> OnboardingSelfTestReport {
            OnboardingSelfTestReport(
                checks: OnboardingSelfTestCheck.allCases.map {
                    .init(
                        check: $0, passed: passed || $0 != .unixSocket,
                        detail: passed ? "Bereit" : "Kein Testsignal empfangen",
                        repairAction: passed ? nil : "App neu starten")
                },
                duration: 0.25)
        }
    }

    final class ActionSpy {
        var calls: [String] = []
        var panes: [SettingsPane] = []
        var completed = 0
    }

    let store = SettingsStore(backing: FixtureKeyValueStore())
    let loginItem: FixtureLoginItem
    let model: SettingsModel
    let accounts: AccountsModel
    let ax: AXSettingsModel
    let screenRecording: ScreenRecordingSettingsModel
    let integration = Integration()
    let spy = ActionSpy()
    let setup: OnboardingSetupModel
    let signingStatus: AppSigningStatus

    init(
        step: OnboardingStep, axGranted: Bool = false, screenGranted: Bool = false,
        login: LoginStartState = .disabled, selfTestPasses: Bool = true,
        signing: AppSigningStatus = .locallySigned,
        detectedStates: [String: ProviderConfigurationState]? = nil,
        accounts: AccountsModel? = nil
    ) {
        store.onboardingSetupStep = step
        loginItem = FixtureLoginItem(state: login)
        // All known tools, a few detected, so the tools page is as long as it gets.
        let detected =
            detectedStates ?? [
                "claude-code": .configured, "codex": .configured,
                "gemini-cli": .configured, "grok": .configured,
            ]
        let integrations = AIProviderCatalog.all.map { provider in
            ProviderIntegrationResult(
                provider: provider.id,
                state: detected[provider.id] ?? .notDetected,
                detectedVersion: detected[provider.id] != nil ? "1.2.3" : nil)
        }
        model = makeIsolatedSettingsModel(
            loginItem: loginItem, providerIntegrations: integrations)
        self.accounts = accounts ?? makeOfflineAccountsModel()
        ax = AXSettingsModel(isTrusted: { axGranted }, onTrustChanged: {})
        ax.poll(notify: false)
        screenRecording = ScreenRecordingSettingsModel(preflight: { screenGranted })
        setup = OnboardingSetupModel(
            settingsStore: store, selfTestService: SelfTest(passed: selfTestPasses),
            integration: integration)
        signingStatus = signing
    }

    var view: OnboardingView {
        OnboardingView(
            setup: setup, model: model, loginStart: model.loginStart, accounts: accounts, ax: ax,
            screenRecording: screenRecording, signingStatus: signingStatus,
            actions: OnboardingActions(
                requestAccessibility: { self.spy.calls.append("requestAccessibility") },
                requestScreenRecording: { self.spy.calls.append("requestScreenRecording") },
                openAccessibilitySettings: { self.spy.calls.append("openAccessibilitySettings") },
                openScreenRecordingSettings: {
                    self.spy.calls.append("openScreenRecordingSettings")
                },
                openAutomationSettings: { self.spy.calls.append("openAutomationSettings") },
                openLoginItemSettings: { self.spy.calls.append("openLoginItemSettings") },
                openSettings: { self.spy.panes.append($0) }),
            onComplete: { self.spy.completed += 1 })
    }
}

/// Hosts a view in a real window, lays it out and lets the first tasks run.
/// Built like `OnboardingWindowController.show()` and `layOut`: a hosting
/// controller in a titled window that `GlassWindow` turns full-size with a
/// transparent title bar, the product minimum, then the requested content
/// size. So the form gets exactly the viewport the product gives it.
@MainActor
func hostOnboarding<V: View>(_ view: V, size: NSSize) -> (NSView, NSWindow) {
    // The window background is not part of the view tree; without it a bitmap
    // capture shows light text on transparent white.
    let hosting = NSHostingController(
        rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentViewController: hosting)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.isReleasedWhenClosed = false
    GlassWindow.configure(window)
    window.contentMinSize = OnboardingWindowLayout.minimumContentSize
    window.setContentSize(size)
    let host = hosting.view
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    return (host, window)
}
