import Foundation
import XCTest
@testable import InstallerKit

final class DevelopmentIsolationGuardTests: XCTestCase {
    private var root: URL!
    private var simulatedRealHome: URL!
    private var devSandboxHome: URL!
    private let relay = RelayInvocation(executable: "/usr/bin/true")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-dev-isolation-\(UUID().uuidString)")
        simulatedRealHome = root.appendingPathComponent("Users/realuser", isDirectory: true)
        devSandboxHome =
            simulatedRealHome
            .appendingPathComponent("Library/Application Support/AISessionMonitor-Dev/provider-home", isDirectory: true)
        try FileManager.default.createDirectory(at: simulatedRealHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: devSandboxHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testDevelopmentBlocksRealHomeTargetsAcrossInstallersUnlessAllowed() throws {
        let realPaths = ProviderConfigurationPaths(root: simulatedRealHome)
        XCTAssertFalse(
            DevelopmentIsolationGuard.allowsWrite(
                to: realPaths.claude,
                isProduction: false,
                allowRealProviders: false,
                realHome: simulatedRealHome))

        let reconciled = ProviderIntegrationManager.reconcile(
            paths: realPaths,
            relayInvocation: relay,
            onlyDetected: false,
            isProduction: false,
            allowRealProviders: false,
            realHome: simulatedRealHome)
        XCTAssertFalse(reconciled.isEmpty)
        for item in reconciled {
            XCTAssertEqual(item.state, .blocked, item.provider)
            XCTAssertEqual(item.reason, .developmentIsolation, item.provider)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: realPaths.claude.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: realPaths.codex.path))

        XCTAssertThrowsError(
            try HookInstaller.install(
                settingsURL: realPaths.claude,
                relayInvocation: relay,
                isProduction: false,
                allowRealProviders: false,
                realHome: simulatedRealHome)
        ) { error in
            XCTAssertTrue(error is DevelopmentIsolationGuard.IsolationError)
        }
        XCTAssertThrowsError(
            try StatusLineInstaller.install(
                settingsURL: realPaths.claude,
                executable: "/usr/bin/true",
                isProduction: false,
                allowRealProviders: false,
                realHome: simulatedRealHome)
        ) { error in
            XCTAssertTrue(error is DevelopmentIsolationGuard.IsolationError)
        }
    }

    func testDevelopmentAllowsSandboxAndTempTargetsAndProductionOrExplicitFlagAllowsRealHome() throws {
        let devPaths = ProviderConfigurationPaths(root: devSandboxHome)
        XCTAssertTrue(
            DevelopmentIsolationGuard.allowsWrite(
                to: devPaths.claude,
                isProduction: false,
                allowRealProviders: false,
                realHome: simulatedRealHome))

        let devResults = ProviderIntegrationManager.reconcile(
            paths: devPaths,
            relayInvocation: relay,
            onlyDetected: false,
            isProduction: false,
            allowRealProviders: false,
            realHome: simulatedRealHome)
        XCTAssertFalse(devResults.contains { $0.reason == .developmentIsolation })

        let realPaths = ProviderConfigurationPaths(root: simulatedRealHome)
        XCTAssertTrue(
            DevelopmentIsolationGuard.allowsWrite(
                to: realPaths.claude,
                isProduction: true,
                allowRealProviders: false,
                realHome: simulatedRealHome))
        XCTAssertTrue(
            DevelopmentIsolationGuard.allowsWrite(
                to: realPaths.claude,
                isProduction: false,
                allowRealProviders: true,
                realHome: simulatedRealHome))

        let allowedWithFlag = ProviderIntegrationManager.reconcile(
            paths: realPaths,
            relayInvocation: relay,
            onlyDetected: false,
            isProduction: false,
            allowRealProviders: true,
            realHome: simulatedRealHome)
        XCTAssertFalse(allowedWithFlag.contains { $0.reason == .developmentIsolation })
    }
}
