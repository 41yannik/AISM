import Foundation
import AppCore
import InstallerKit
import UIModel

/// A settings model on a throwaway directory and in-memory preferences: no
/// test may touch the real provider configuration or defaults.
@MainActor
func makeIsolatedSettingsModel(
    loginState: LoginStartState = .disabled,
    loginItem: FixtureLoginItem? = nil,
    providerIntegrations: [ProviderIntegrationResult] = [],
    optedOut: Bool = false,
    backing: FixtureKeyValueStore? = nil,
    onHotkeyChanged: @escaping (HotkeyConfig?) -> HotkeyRegistrationResult = { _ in .success }
) -> SettingsModel {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("aism-settings-fixture-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = SettingsStore(backing: backing ?? FixtureKeyValueStore())
    if optedOut { try? store.recordProviderSetupOptOut() }
    return SettingsModel(
        settingsURL: directory.appendingPathComponent("settings.json"),
        providerHomeURL: directory,
        relayInvocation: RelayInvocation(executable: directory.appendingPathComponent("aism").path),
        settingsStore: store,
        loginStart: LoginStartModel(control: loginItem ?? FixtureLoginItem(state: loginState)),
        onHotkeyChanged: onHotkeyChanged,
        providerIntegrations: { providerIntegrations })
}

final class FixtureKeyValueStore: KeyValueStore {
    var strings: [String: String] = [:]
    var bools: [String: Bool] = [:]
    func string(forKey key: String) -> String? { strings[key] }
    func setString(_ value: String?, forKey key: String) { strings[key] = value }
    func bool(forKey key: String) -> Bool { bools[key] ?? false }
    func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
}

final class FixtureLoginItem: LoginItemControlling {
    var state: LoginStartState
    private(set) var setCalls: [Bool] = []
    init(state: LoginStartState) { self.state = state }
    func currentState() -> LoginStartState { state }
    func setEnabled(_ on: Bool) throws {
        setCalls.append(on)
        state = on ? .enabled : .disabled
    }
}
