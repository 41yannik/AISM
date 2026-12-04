import XCTest
@testable import InstallerKit

/// RF-04: configuration preservation across supported and refused mutations.
final class ReadinessOwnershipEvidenceTests: XCTestCase {
    private let executable = "/fixture/current/aism"
    private var settings: URL!

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-readiness-ownership-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: settings.deletingLastPathComponent())
    }

    private func write(_ command: String) throws {
        try JSONSerialization.data(withJSONObject: [
            "statusLine": ["type": "command", "command": command, "padding": 2],
            "model": "fixture-model",
        ]).write(to: settings)
    }

    private func command() throws -> String? {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
        return (root?["statusLine"] as? [String: Any])?["command"] as? String
    }

    func testRF04InstallUninstallPreservesUserAddedPipeline() throws {
        let original = "'/fixture/old/aism' statusline | /usr/bin/sed 's/ctx/context/'"
        try write(original)
        let before = try Data(contentsOf: settings)
        XCTAssertThrowsError(try StatusLineInstaller.install(settingsURL: settings, executable: executable))
        XCTAssertThrowsError(try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable))
        XCTAssertEqual(try Data(contentsOf: settings), before)
        XCTAssertEqual(try command(), original)
    }

    func testRF04InvalidWrappedCommandMustRemainUntouched() throws {
        try write("'/fixture/old/aism' statusline --wrap !!!")
        let before = try Data(contentsOf: settings)
        // A malformed owned-looking command must be refused, not normalized.
        XCTAssertThrowsError(try StatusLineInstaller.install(settingsURL: settings, executable: executable))
        let after = try Data(contentsOf: settings)
        XCTAssertEqual(after, before)
        XCTAssertEqual(StatusLineInstaller.status(settingsURL: settings, executable: executable), .malformed)
    }

    func testRF04WhitespaceInForeignCommandRoundTripsExactly() throws {
        let original = "  /fixture/foreign-status --style compact  "
        try write(original)
        _ = try StatusLineInstaller.install(settingsURL: settings, executable: executable)
        _ = try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable)
        let restored = try command()
        XCTAssertEqual(restored, original)
    }

    func testRF04UnrelatedForeignCommandRoundTripsAndPreservesOtherKeys() throws {
        let original = "/fixture/foreign-status --style 'compact one'"
        try write(original)
        _ = try StatusLineInstaller.install(settingsURL: settings, executable: executable)
        XCTAssertFalse(try StatusLineInstaller.install(settingsURL: settings, executable: executable).changed)
        _ = try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable)
        XCTAssertEqual(try command(), original)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any])
        XCTAssertEqual(root["model"] as? String, "fixture-model")
        XCTAssertEqual((root["statusLine"] as? [String: Any])?["padding"] as? Int, 2)
    }

    func testRF04UninstallDoesNotTouchAnUnwrappedForeignCommand() throws {
        try write("/fixture/foreign-status")
        let before = try Data(contentsOf: settings)
        XCTAssertFalse(try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable).changed)
        XCTAssertEqual(try Data(contentsOf: settings), before)
    }

    func testRF04AmbiguousAndModifiedBridgeFormsAreRefusedWithoutAnyWrite() throws {
        let prefix = "'/fixture/current/aism' statusline"
        for original in [
            prefix + " | cat", prefix + ">/fixture/output", prefix + "; echo other",
            prefix + " --unknown", prefix + " --wrap", prefix + " --wrap ''",
            prefix + " --wrap !!!", prefix + " --wrap YQ== extra",
            prefix + " '", prefix + " \\",
            "'/fixture/unrelated/aism' statusline",
            "\"/fixture/current/aism\" statusline",
        ] {
            try write(original)
            let before = try Data(contentsOf: settings)
            XCTAssertEqual(StatusLineInstaller.status(settingsURL: settings, executable: executable), .malformed, original)
            XCTAssertThrowsError(try StatusLineInstaller.install(settingsURL: settings, executable: executable), original)
            XCTAssertThrowsError(try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable), original)
            XCTAssertEqual(try Data(contentsOf: settings), before, original)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: settings.deletingLastPathComponent().path),
                ["settings.json"], "refusal must not even create a backup")
        }
    }

    func testRF04ForeignWhitespaceOnlyAndUnicodeCommandsRestoreExactly() throws {
        for original in [" \n\t ", " printf '%s' 'Grüße'\n", "echo \"it's mine\""] {
            try write(original)
            _ = try StatusLineInstaller.install(settingsURL: settings, executable: executable)
            _ = try StatusLineInstaller.uninstall(settingsURL: settings, executable: executable)
            XCTAssertEqual(try command(), original)
        }
    }
}
