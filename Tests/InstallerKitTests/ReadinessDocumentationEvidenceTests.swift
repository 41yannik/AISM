import XCTest
import InstallerKit

/// RF-06 compares current operating claims to executable contracts. Historical
/// plans are intentionally excluded; these are narrow regression checks.
final class ReadinessDocumentationEvidenceTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testRF06OperatingLimitationsDoNotDenyAnImplementedOpenCodeInstaller() throws {
        XCTAssertTrue(ProviderIntegrationManager.supportedProviders.contains("opencode"))
        let limitations = try read("docs/release/known-limitations.md")
        XCTAssertFalse(limitations.contains("OpenCode ist nicht unterstützt"))
    }

    func testRF06OperatingLimitationsDoNotAdvertiseAnApplicationOnlyFallback() throws {
        let limitations = try read("docs/release/known-limitations.md")
        let policy = try read("Sources/AppCore/NavigationActivationPolicy.swift")
        XCTAssertTrue(policy.contains("case .sessionRowClick, .remedyClick: return true"))
        XCTAssertFalse(limitations.contains("höchstens die\n  eindeutig bekannte Host-App aktiviert"))
    }

    func testRF06OperatingLimitationsAcknowledgeExistingComposedHoverCoverage() throws {
        let harness = try read("Tests/AppKitUITests/PanelHoverLifecycleIntegrationTests.swift")
        XCTAssertTrue(harness.contains("func testStationaryPointerSurvivesTenRefreshes"))
        let limitations = try read("docs/release/known-limitations.md")
        XCTAssertFalse(limitations.contains("one-second row refresh are not covered end to end"))
    }
}
