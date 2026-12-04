import XCTest
import HookContract
@testable import InstallerKit

/// The installer registers hooks in Claude Code's settings; the receiver
/// accepts hooks from the socket. If these two allowlists diverge, a hook is
/// silently either never registered or always dropped. Lock them together.
final class AllowlistConsistencyTests: XCTestCase {
    func testClaudeInstallerOnlyManagesReceiverSupportedHookEvents() {
        XCTAssertTrue(
            Set(HookInstaller.managedHookEvents)
                .isSubset(of: HookEventMapper.supportedHookEvents)
        )
        // PermissionResult and Interrupt are Kimi-native events; InputResult
        // is runtime-only; StatusUnknown is OpenCode-only. Keeping them out
        // of Claude's installer does not
        // make them unsupported by relay.
        XCTAssertEqual(
            HookEventMapper.supportedHookEvents
                .subtracting(HookInstaller.managedHookEvents),
            ["PermissionResult", "InputResult", "Interrupt", "StatusUnknown"]
        )
    }

    func testMuseInstallerEventsAreASubsetOfSupportedHookEvents() {
        XCTAssertTrue(
            Set(ProviderIntegrationManager.museEvents)
                .isSubset(of: HookEventMapper.supportedHookEvents))
    }
}
