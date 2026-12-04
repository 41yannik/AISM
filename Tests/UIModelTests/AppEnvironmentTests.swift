import XCTest
@testable import UIModel

/// The resolution matrix for `AppEnvironment.resolve`. The rule under test:
/// an unbundled or unpackaged binary is development, and no environment
/// variable promotes it to production. Only `AISM_ENVIRONMENT=test` is
/// honoured, for explicit test launches.
final class AppEnvironmentTests: XCTestCase {

    private let productionID = "de.yannik.AISessionMonitor"
    private let developmentID = "de.yannik.AISessionMonitor.dev"

    func testAnUnbundledBinaryIsDevelopment() {
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: nil, releaseChannel: nil, environmentVariable: nil),
            .development)
    }

    func testTheEnvironmentVariableCannotPromoteAnUnbundledBinary() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: nil, releaseChannel: nil, environmentVariable: "production"),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: nil, releaseChannel: "Direct-Beta", environmentVariable: "production"),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: nil, releaseChannel: nil, environmentVariable: "PRODUCTION"),
            .development)
    }

    func testTheEnvironmentVariableCannotPromoteAnUnpackagedBundle() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID,
                releaseChannel: AppEnvironment.placeholderReleaseChannel,
                environmentVariable: "production"),
            .development)
    }

    func testTheProductionBundleWithThePlaceholderChannelIsDevelopment() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID,
                releaseChannel: AppEnvironment.placeholderReleaseChannel,
                environmentVariable: nil),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: productionID, releaseChannel: nil, environmentVariable: nil),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: productionID, releaseChannel: "", environmentVariable: nil),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: productionID, releaseChannel: "  ", environmentVariable: nil),
            .development)
    }

    func testTheDevelopmentBundleIdentifierIsDevelopment() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: developmentID, releaseChannel: "Direct-Beta", environmentVariable: nil),
            .development)
    }

    func testTheDevelopmentChannelIsDevelopmentEvenUnderTheProductionIdentifier() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID, releaseChannel: "Development", environmentVariable: nil),
            .development)
    }

    func testTheProductionBundleWithARealChannelIsProduction() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID, releaseChannel: "Direct-Beta", environmentVariable: nil),
            .production)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID, releaseChannel: "Direct-Beta", environmentVariable: "production"),
            .production)
    }

    /// A foreign identifier (the packaging fixture, an XCTest runner) is not
    /// the product and therefore never production.
    func testAForeignBundleIdentifierIsDevelopment() {
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: "de.yannik.AISessionMonitor.fixture",
                releaseChannel: "Direct-Beta", environmentVariable: nil),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: "com.apple.dt.xctest.tool",
                releaseChannel: nil, environmentVariable: nil),
            .development)
    }

    func testOnlyTheTestValueOfTheEnvironmentVariableIsHonoured() {
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: nil, releaseChannel: nil, environmentVariable: "test"),
            .test)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundleIdentifier: productionID, releaseChannel: "Direct-Beta", environmentVariable: "test"),
            .test, "an explicit test launch demotes even a production bundle")
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: nil, releaseChannel: nil, environmentVariable: "development"),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: nil, releaseChannel: nil, environmentVariable: "staging"),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(bundleIdentifier: nil, releaseChannel: nil, environmentVariable: ""),
            .development)
    }

    func testTheIdentifiersAndTheVariableNameArePinned() {
        XCTAssertEqual(AppEnvironment.productionBundleIdentifier, "de.yannik.AISessionMonitor")
        XCTAssertEqual(AppEnvironment.developmentBundleIdentifier, "de.yannik.AISessionMonitor.dev")
        XCTAssertEqual(AppEnvironment.placeholderReleaseChannel, "__RELEASE_CHANNEL__")
        XCTAssertEqual(AppEnvironment.developmentReleaseChannel, "Development")
        XCTAssertEqual(AppEnvironment.environmentVariableName, "AISM_ENVIRONMENT")
        XCTAssertEqual(AppEnvironment.production.displayName, "AISM")
        XCTAssertEqual(AppEnvironment.development.displayName, "AISM Dev")
        XCTAssertEqual(AppEnvironment.test.displayName, "AISM Test")
    }

    /// The test runner is a bundle with a foreign identifier and no channel,
    /// so the convenience reads as development here. It must never read as
    /// production from a test.
    func testTheConvenienceResolvesTheTestRunnerAsDevelopment() {
        XCTAssertEqual(
            AppEnvironment.resolve(bundle: Bundle(for: AppEnvironmentTests.self), environment: [:]),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundle: Bundle(for: AppEnvironmentTests.self),
                environment: ["AISM_ENVIRONMENT": "production"]),
            .development)
        XCTAssertEqual(
            AppEnvironment.resolve(
                bundle: Bundle(for: AppEnvironmentTests.self),
                environment: ["AISM_ENVIRONMENT": "test"]),
            .test)
    }
}
