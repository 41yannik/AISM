import XCTest
import UIModel

/// Provider CLIs decorate `--version` differently; settings details and
/// onboarding show only the number (owner feedback 2026-10-06).
final class ProviderVersionTextTests: XCTestCase {
    func testKnownCLIShapesReduceToTheNumber() {
        XCTAssertEqual(ProviderVersionText.display("2.1.287 (Claude Code)"), "2.1.287")
        XCTAssertEqual(ProviderVersionText.display("codex-cli 0.160.0"), "0.160.0")
        XCTAssertEqual(ProviderVersionText.display("0.1.15"), "0.1.15")
        XCTAssertEqual(ProviderVersionText.display("  grok v1.4.2\n"), "1.4.2")
        XCTAssertEqual(ProviderVersionText.display("Gemini CLI 0.9"), "0.9")
    }

    func testPrereleaseAndBuildSuffixesStay() {
        XCTAssertEqual(ProviderVersionText.display("tool 1.2.3-beta.1 (abc)"), "1.2.3-beta.1")
        XCTAssertEqual(ProviderVersionText.display("1.2.3+build.7"), "1.2.3+build.7")
    }

    func testFirstVersionTokenWins() {
        XCTAssertEqual(ProviderVersionText.display("cli 3.0.1 (node 22.4.0)"), "3.0.1")
    }

    func testWithoutAVersionTheRawLineStays() {
        XCTAssertEqual(ProviderVersionText.display(" nightly "), "nightly")
        XCTAssertEqual(ProviderVersionText.display("build 42"), "build 42")
        XCTAssertEqual(ProviderVersionText.display(""), "")
    }
}
