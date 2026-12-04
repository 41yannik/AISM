import XCTest
@testable import AppCore

/// Every named suite becomes a real file in `~/Library/Preferences`; only the
/// sandbox prefix may be named, so each one is findable and removable.
final class PreferenceSuiteNamePolicyTests: XCTestCase {

    func testTheSandboxPrefixIsAccepted() {
        XCTAssertTrue(PreferenceSuiteNamePolicy.isAllowedSuiteName("aism.sandbox.0123abcd"))
        XCTAssertTrue(
            PreferenceSuiteNamePolicy.isAllowedSuiteName(
                "aism.sandbox.\(UUID().uuidString)"))
        XCTAssertNil(
            PreferenceSuiteNamePolicy.refusal(arguments: [
                "serve", "--preferences-suite", "aism.sandbox.0123abcd",
                "--legacy-preferences-suite", "aism.sandbox.0123abcd-legacy",
            ]))
    }

    func testProductionDevelopmentAndGlobalDomainsAreRefused() {
        for name in [
            "de.yannik.AISessionMonitor",
            "de.yannik.AISessionMonitor.dev",
            "de.yannik.AISessionMonitor.test.0123abcd",
            "aism",
            "NSGlobalDomain",
            "",
            "aism.sandbox.",
            "aism.sandbox.short",
            "aism.sandbox.has.dot.inside",
            "aism.sandbox.../../x1234567",
            "aism.sandbox.\(String(repeating: "a", count: 65))",
            "AISM.sandbox.0123abcd",
        ] {
            XCTAssertFalse(PreferenceSuiteNamePolicy.isAllowedSuiteName(name), name)
            let refusal = PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--preferences-suite", name])
            XCTAssertNotNil(refusal, name)
            XCTAssertFalse(refusal?.contains("\n") == true)
        }
    }

    func testTheLegacySuiteIsCheckedToo() {
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(arguments: [
                "serve", "--preferences-suite", "aism.sandbox.0123abcd",
                "--legacy-preferences-suite", "aism",
            ]))
    }

    func testASuiteFlagWithoutAValueIsRefused() {
        XCTAssertNotNil(PreferenceSuiteNamePolicy.refusal(arguments: ["status", "--preferences-suite"]))
    }

    func testAFileNeedsAnAbsolutePath() {
        XCTAssertNil(
            PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--preferences-file", "/tmp/x/prefs.plist"]))
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--preferences-file", "prefs.plist"]))
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--preferences-file"]))
    }

    func testFileAndSuiteCannotBeCombined() {
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(arguments: [
                "status", "--preferences-file", "/tmp/p.plist",
                "--preferences-suite", "aism.sandbox.0123abcd",
            ]))
    }

    func testALegacyFileNeedsARecordingFile() {
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--legacy-preferences-file", "/tmp/l.plist"]))
        XCTAssertNil(
            PreferenceSuiteNamePolicy.refusal(arguments: [
                "status", "--preferences-file", "/tmp/p.plist",
                "--legacy-preferences-file", "/tmp/l.plist",
            ]))
    }

    /// A legacy flag alone would leave the recording domain at the real
    /// product domain, so it fails closed whichever recording flag is missing.
    func testALegacyFlagWithoutARecordingFlagIsRefused() {
        for arguments in [
            ["uninstall-hooks", "--legacy-preferences-suite", "aism.sandbox.0123abcd"],
            [
                "uninstall-hooks", "--provider-home", "/tmp/h",
                "--legacy-preferences-suite", "aism.sandbox.0123abcd",
            ],
            ["uninstall-hooks", "--legacy-preferences-file", "/tmp/l.plist"],
            [
                "uninstall-hooks", "--preferences-file", "/tmp/p.plist",
                "--legacy-preferences-suite", "aism.sandbox.0123abcd",
            ],
        ] {
            let refusal = PreferenceSuiteNamePolicy.refusal(arguments: arguments)
            XCTAssertNotNil(refusal, arguments.joined(separator: " "))
            XCTAssertFalse(refusal?.contains("\n") == true)
        }
        XCTAssertEqual(
            PreferenceSuiteNamePolicy.refusal(arguments: [
                "uninstall-hooks", "--legacy-preferences-suite", "aism.sandbox.0123abcd",
            ]),
            "--legacy-preferences-suite needs --preferences-suite")
    }

    /// A preferences file is written directly, outside cfprefsd, so it may not
    /// be a file cfprefsd owns: nothing under a home's `Library/Preferences`,
    /// however the path is spelled, and no protected domain's name anywhere.
    func testAPreferencesFileOwnedByCfprefsdIsRefused() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-prefs-policy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let preferences = home.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: preferences)
        let elsewhere = root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

        let refused = [
            preferences.appendingPathComponent("aism.sandbox.0123abcd.plist").path,
            preferences.path,
            home.path + "/Library/Caches/../Preferences/x.plist",
            home.path + "/./Library//Preferences/x.plist",
            link.appendingPathComponent("x.plist").path,
            home.path + "/library/preferences/x.plist",
            elsewhere.appendingPathComponent("de.yannik.AISessionMonitor.plist").path,
            elsewhere.appendingPathComponent("de.yannik.AISessionMonitor.dev.plist").path,
            elsewhere.appendingPathComponent("aism.plist").path,
            elsewhere.appendingPathComponent("NSGlobalDomain.plist").path,
            elsewhere.appendingPathComponent(".GlobalPreferences.plist").path,
            elsewhere.appendingPathComponent("De.Yannik.AISessionMonitor.PLIST").path,
        ]
        for path in refused {
            for flag in PreferenceSuiteNamePolicy.fileFlags {
                var arguments = ["status", flag, path]
                if flag == "--legacy-preferences-file" {
                    arguments += ["--preferences-file", elsewhere.appendingPathComponent("p.plist").path]
                }
                let refusal = PreferenceSuiteNamePolicy.refusal(arguments: arguments, homes: [home])
                XCTAssertNotNil(refusal, "\(flag) \(path)")
                XCTAssertFalse(refusal?.contains("\n") == true)
            }
        }
        for path in [
            elsewhere.appendingPathComponent("preferences.plist").path,
            elsewhere.appendingPathComponent("aism.sandbox.0123abcd.plist").path,
            home.appendingPathComponent("Library/Caches/preferences.plist").path,
        ] {
            XCTAssertNil(
                PreferenceSuiteNamePolicy.refusal(
                    arguments: ["status", "--preferences-file", path], homes: [home]),
                path)
        }
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: preferences.path).isEmpty,
            "the policy only inspects paths")
    }

    /// The default homes include the account's real home, so the real
    /// Preferences directory is refused without any injected home. Only the
    /// path string is checked; nothing is created there.
    func testTheRealPreferencesDirectoryIsRefusedByDefault() {
        let real = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Preferences/aism.sandbox.0123abcd.plist")
        XCTAssertNotNil(
            PreferenceSuiteNamePolicy.refusal(
                arguments: ["status", "--preferences-file", real]))
    }

    func testNoPreferenceArgumentsPass() {
        XCTAssertNil(PreferenceSuiteNamePolicy.refusal(arguments: ["status"]))
    }
}
