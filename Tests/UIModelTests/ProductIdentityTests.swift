import Foundation
import XCTest
@testable import UIModel

final class ProductIdentityTests: XCTestCase {
    func testExplicitIdentityKeepsReleaseMetadataTogether() {
        let identity = ProductIdentity(
            version: "0.1.0", build: "7",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta",
            sourceRevision: "2ad4a12327ec3d5f9fcbae5ef1f0cc32274f5794",
            sourceState: .clean)

        XCTAssertEqual(identity.version, "0.1.0")
        XCTAssertEqual(identity.build, "7")
        XCTAssertEqual(identity.bundleIdentifier, "de.yannik.AISessionMonitor")
        XCTAssertEqual(identity.releaseChannel, "Direct Beta")
        XCTAssertEqual(identity.sourceRevision, "2ad4a12327ec3d5f9fcbae5ef1f0cc32274f5794")
        XCTAssertEqual(identity.sourceState, .clean)
        XCTAssertEqual(identity.sourceDescription, "2ad4a12327ec (sauber)")
    }

    func testDevelopmentIdentityFallsBackToUnknownProvenance() {
        let identity = ProductIdentity(
            version: "Entwicklungsbuild", build: "lokal",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Entwicklung")

        XCTAssertEqual(identity.sourceRevision, "unbekannt")
        XCTAssertEqual(identity.sourceState, .unknown)
        XCTAssertEqual(identity.sourceDescription, "unbekannt (unbekannt)")
    }

    func testBundleWithoutProvenanceMetadataIsExplicitlyUnknown() {
        let identity = ProductIdentity.from(bundle: Bundle(for: ProductIdentityTests.self))

        XCTAssertEqual(identity.sourceRevision, "unbekannt")
        XCTAssertEqual(identity.sourceState, .unknown)
    }

    /// A hand-built identity is a development build; only `from(bundle:)`
    /// can resolve production, and the test runner's bundle never does.
    func testTheEnvironmentDefaultsToDevelopmentAndNamesTheInstance() {
        let identity = ProductIdentity(
            version: "0.1.0", build: "7",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta")
        XCTAssertEqual(identity.environment, .development)
        XCTAssertEqual(identity.displayName, "AISM Dev")

        let fromBundle = ProductIdentity.from(bundle: Bundle(for: ProductIdentityTests.self))
        XCTAssertNotEqual(fromBundle.environment, .production)

        let production = ProductIdentity(
            version: "0.1.0", build: "7",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta", environment: .production)
        XCTAssertEqual(production.displayName, "AISM")
        XCTAssertEqual(
            ProductIdentity.from(bundle: Bundle(for: ProductIdentityTests.self), environment: .test).displayName,
            "AISM Test")
    }

    func testDirtySourceIsNamedExplicitly() {
        let identity = ProductIdentity(
            version: "0.1.0", build: "8",
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta",
            sourceRevision: "abcdef1234567890",
            sourceState: .dirty)

        XCTAssertEqual(
            identity.sourceDescription,
            "abcdef123456 (mit lokalen Änderungen)")
    }
}
