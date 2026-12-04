import XCTest

/// Source lint: no test or script may open a CFPreferences suite.
///
/// cfprefsd ignores `HOME` and `CFFIXED_USER_HOME`, so every named suite
/// becomes a real file in `~/Library/Preferences`, and
/// `removePersistentDomain` empties it but leaves it behind. By 2026-10-10
/// test runs had left about 9,600 such files. Tests and scripts isolate
/// preferences with `--preferences-file` instead. This test fails on any new
/// use of the tokens below outside the allowlist, so the leak cannot come
/// back unnoticed.
///
/// The suite openers and the `AppConfig` suite labels are scanned in
/// `Sources/` as well: a new code path that builds a store from a suite name
/// must be looked at, even though `SettingsStore.persisted` refuses names
/// outside `aism.sandbox.` on its own.
final class PreferenceSuiteUsageLintTests: XCTestCase {

    /// Ways to open a suite or to hand a suite name to the app.
    private static let suiteOpenerTokens = [
        "UserDefaults(suiteName",
        "userDefaultsSuite",
        "preferencesSuiteName:",
        "legacyPreferencesSuiteName:",
    ]

    /// Scanned in `Tests/` and `scripts/`.
    private static let tokens =
        suiteOpenerTokens + [
            "--preferences-suite",
            "removePersistentDomain",
            "/usr/bin/defaults",
            "defaults write",
            "\"defaults\"",
            "'defaults'",
        ]

    /// (repository-relative path, token) -> the number of code lines allowed.
    /// Each entry opens no suite: the policy tests pass the flag as a string
    /// to a pure function or assert a refusal message, the CLI refusal row
    /// exits 2 before any store opens, the own-identifier check is a
    /// Foundation rule that returns nil without creating a domain, and the
    /// cleanup script is the tool that removes leftovers.
    /// In `Sources/`, the allowed sites are the one opener with its default
    /// use in `SettingsStore.persisted`, the `AppConfig` fields and their
    /// initializers, and the CLI handing its parsed flags to `AppConfig`.
    private static let allowed: [String: [String: Int]] = [
        "Tests/AppCoreTests/PreferenceSuiteNamePolicyTests.swift": ["--preferences-suite": 6],
        "Tests/AppCoreTests/PreferenceWriteSandboxPolicyTests.swift": ["--preferences-suite": 4],
        "Tests/AISMCLITests/PreferenceWriteSandboxGuardTests.swift": ["--preferences-suite": 2],
        "Tests/AISMCLITests/UninstallPersistenceTests.swift": ["--preferences-suite": 1],
        "Tests/UIModelTests/SettingsStoreTests.swift": [
            "UserDefaults(suiteName": 1, "userDefaultsSuite": 1,
        ],
        "scripts/cleanup-preference-sandboxes.sh": ["/usr/bin/defaults": 1],
        "Sources/UIModel/SettingsStore.swift": [
            "UserDefaults(suiteName": 1, "userDefaultsSuite": 2,
        ],
        "Sources/AppKitUI/AppRunner.swift": [
            "preferencesSuiteName:": 3, "legacyPreferencesSuiteName:": 3,
        ],
        "Sources/AISMCLI/main.swift": [
            "preferencesSuiteName:": 1, "legacyPreferencesSuiteName:": 1,
        ],
    ]

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func scannedFiles() throws -> [String] {
        let manager = FileManager.default
        var paths: [String] = []
        for folder in ["Tests", "scripts", "Sources"] {
            let base = repositoryRoot.appendingPathComponent(folder)
            guard let enumerator = manager.enumerator(atPath: base.path) else {
                XCTFail("cannot list \(folder)")
                continue
            }
            for case let relative as String in enumerator {
                let extensionName = (relative as NSString).pathExtension
                guard ["swift", "py", "sh", ""].contains(extensionName) else { continue }
                var isDirectory: ObjCBool = false
                let full = base.appendingPathComponent(relative).path
                guard manager.fileExists(atPath: full, isDirectory: &isDirectory),
                    !isDirectory.boolValue
                else { continue }
                paths.append("\(folder)/\(relative)")
            }
        }
        return paths.sorted()
    }

    /// Comment lines are documentation, not uses.
    private func isComment(_ line: Substring) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        return trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("*")
    }

    func testNoTestOrScriptOpensAPreferenceSuite() throws {
        let ownPath = "Tests/AISMCLITests/PreferenceSuiteUsageLintTests.swift"
        let files = try scannedFiles()
        XCTAssertTrue(
            files.contains("Tests/UIModelTests/SettingsStoreTests.swift"),
            "the scan must reach the test sources")
        XCTAssertTrue(
            files.contains("Sources/UIModel/SettingsStore.swift"),
            "the scan must reach the product sources")
        var found: [String: [String: Int]] = [:]
        for path in files where path != ownPath {
            let url = repositoryRoot.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n", omittingEmptySubsequences: false)
            where !isComment(line) {
                let scanned = path.hasPrefix("Sources/") ? Self.suiteOpenerTokens : Self.tokens
                for token in scanned where line.contains(token) {
                    found[path, default: [:]][token, default: 0] += 1
                }
            }
        }

        var violations: [String] = []
        for (path, counts) in found {
            for (token, count) in counts {
                let limit = Self.allowed[path]?[token] ?? 0
                if count > limit {
                    violations.append("\(path): \(count)x \(token) (allowed \(limit))")
                }
            }
        }
        XCTAssertEqual(
            violations.sorted(), [],
            "use --preferences-file in a temp directory instead of a CFPreferences suite")
    }
}
