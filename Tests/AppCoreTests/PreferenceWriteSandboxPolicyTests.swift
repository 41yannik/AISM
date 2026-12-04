import XCTest
@testable import AppCore

/// A CLI run that points any path at a sandbox but leaves the app preferences
/// on the real domain must not write those preferences. The DeepSeek review
/// reproduced `uninstall-hooks` recording the opt-out in the real domain from
/// an otherwise fully sandboxed run.
final class PreferenceWriteSandboxPolicyTests: XCTestCase {

    func testEachSandboxFlagWithoutASuiteIsRefused() {
        for flag in ["--socket", "--state", "--settings", "--provider-home"] {
            let refusal = PreferenceWriteSandboxPolicy.refusal(
                command: "uninstall-hooks", arguments: ["uninstall-hooks", flag, "/tmp/x"])
            let message = try? XCTUnwrap(refusal, "\(flag) without a suite must be refused")
            XCTAssertTrue(message?.contains(flag) == true, message ?? "")
            XCTAssertTrue(message?.contains("--preferences-file") == true, message ?? "")
            XCTAssertTrue(message?.contains("--preferences-suite") == true, message ?? "")
            XCTAssertFalse(message?.contains("\n") == true, "the refusal is one line")
        }
    }

    func testEverySandboxFlagGivenIsNamedInTheRefusal() {
        let refusal = PreferenceWriteSandboxPolicy.refusal(
            command: "install-hooks",
            arguments: ["install-hooks", "--state", "/tmp/s", "--provider-home", "/tmp/h"])
        XCTAssertEqual(
            refusal,
            "install-hooks writes app preferences; --state, --provider-home given without "
                + "--preferences-file or --preferences-suite, refusing to write the real preference domain")
    }

    func testASuiteAllowsTheWriteForEverySandboxFlag() {
        for flag in ["--socket", "--state", "--settings", "--provider-home"] {
            XCTAssertNil(
                PreferenceWriteSandboxPolicy.refusal(
                    command: "uninstall-hooks",
                    arguments: [
                        "uninstall-hooks", flag, "/tmp/x",
                        "--preferences-suite", "aism.sandbox.0123abcd",
                    ]))
        }
    }

    func testAPreferencesFileAllowsTheWriteForEverySandboxFlag() {
        for flag in ["--socket", "--state", "--settings", "--provider-home"] {
            XCTAssertNil(
                PreferenceWriteSandboxPolicy.refusal(
                    command: "uninstall-hooks",
                    arguments: [
                        "uninstall-hooks", flag, "/tmp/x",
                        "--preferences-file", "/tmp/x/prefs.plist",
                    ]))
        }
    }

    /// The plain, unsandboxed call is the real user's command and writes the
    /// real domain on purpose.
    func testNoSandboxFlagAllowsTheRealDomain() {
        XCTAssertNil(
            PreferenceWriteSandboxPolicy.refusal(
                command: "uninstall-hooks", arguments: ["uninstall-hooks"]))
        XCTAssertNil(
            PreferenceWriteSandboxPolicy.refusal(
                command: "install-hooks",
                arguments: ["install-hooks", "--relay-command", "/usr/bin/true"]))
    }

    /// `--preferences-suite` as the last argument has no value, so the CLI
    /// falls back to the real domain. That must not count as a suite.
    func testASuiteFlagWithoutAValueDoesNotCount() {
        XCTAssertNotNil(
            PreferenceWriteSandboxPolicy.refusal(
                command: "uninstall-hooks",
                arguments: ["uninstall-hooks", "--socket", "/tmp/s", "--preferences-suite"]))
        XCTAssertNotNil(
            PreferenceWriteSandboxPolicy.refusal(
                command: "uninstall-hooks",
                arguments: ["uninstall-hooks", "--socket", "/tmp/s", "--preferences-file"]))
    }
}
