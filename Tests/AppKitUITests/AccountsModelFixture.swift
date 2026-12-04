import Foundation
import AccountKit
import AppCore

/// An accounts model that touches nothing: no Keychain, no network, no CLI.
@MainActor
func makeOfflineAccountsModel(
    secrets: InMemorySecretStore = InMemorySecretStore(),
    executables: Set<String> = [],
    runStatus:
        @escaping @Sendable (String, [String]) async
        -> (exitCode: Int32, stdout: String, stderr: String)? = { _, _ in nil }
) -> AccountsModel {
    AccountsModel(
        environment: .init(
            secrets: secrets,
            fetcher: AccountBalanceFetcher(),
            executablePath: { executables.contains($0) ? "/bin/\($0)" : nil },
            runStatus: runStatus,
            homeFileExists: { _ in false },
            claudeSnapshot: { nil },
            codexWindows: { nil },
            runLogin: { _, _, _, _ in .exited(0) }))
}
