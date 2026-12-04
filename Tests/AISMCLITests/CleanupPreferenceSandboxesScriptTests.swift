import XCTest

/// Black-box checks of `scripts/cleanup-preference-sandboxes.sh` against a
/// temporary tree via `--directory`. The script's safety claims are its
/// contract: without `--apply` nothing is removed, and the real domains,
/// symlinks and non-files are never candidates. `--apply` is only ever passed
/// together with `--directory`, which the script refuses with exit 2 before it
/// scans anything; the candidate names carry a random part, so even a
/// regression could only address a domain that does not exist.
final class CleanupPreferenceSandboxesScriptTests: XCTestCase {

    private var scriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("scripts/cleanup-preference-sandboxes.sh")
    }

    private let protectedNames = [
        "de.yannik.AISessionMonitor",
        "de.yannik.AISessionMonitor.dev",
        "aism",
        "NSGlobalDomain",
    ]

    private var root: URL!
    private var tree: URL!
    private var candidate: String!
    private var symlinkName: String!
    private var directoryName: String!

    override func setUpWithError() throws {
        let manager = FileManager.default
        root = manager.temporaryDirectory
            .appendingPathComponent("aism-cleanup-script-\(UUID().uuidString)")
        tree = root.appendingPathComponent("Preferences")
        let outside = root.appendingPathComponent("outside")
        try manager.createDirectory(at: tree, withIntermediateDirectories: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)

        let random = String(UUID().uuidString.prefix(8)).lowercased()
        candidate = "aism.sandbox.fx\(random)"
        symlinkName = "aism.sandbox.ln\(random)"
        directoryName = "aism.sandbox.dr\(random)"

        for name in protectedNames {
            try Data("protected \(name)".utf8)
                .write(to: tree.appendingPathComponent("\(name).plist"))
        }
        try Data("candidate".utf8).write(to: tree.appendingPathComponent("\(candidate!).plist"))
        let target = outside.appendingPathComponent("target.plist")
        try Data("symlink target".utf8).write(to: target)
        try manager.createSymbolicLink(
            at: tree.appendingPathComponent("\(symlinkName!).plist"), withDestinationURL: target)
        try manager.createDirectory(
            at: tree.appendingPathComponent("\(directoryName!).plist"),
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func runScript(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()  // nosemgrep: aism-process-construction -- test runs the sandbox-cleanup script
        // nosemgrep: aism-process-runs-shell-or-interpreter -- the script under test is a shell script
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = root.path
        environment["CFFIXED_USER_HOME"] = root.path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Every entry of the tree with its bytes (or link destination), so any
    /// removal, rewrite or retargeting shows up as a difference.
    private func snapshot() throws -> [String: String] {
        let manager = FileManager.default
        var entries: [String: String] = [:]
        for name in try manager.contentsOfDirectory(atPath: tree.path) {
            let path = tree.appendingPathComponent(name).path
            if let destination = try? manager.destinationOfSymbolicLink(atPath: path) {
                entries[name] = "link:\(destination)"
                continue
            }
            var isDirectory: ObjCBool = false
            _ = manager.fileExists(atPath: path, isDirectory: &isDirectory)
            entries[name] =
                isDirectory.boolValue
                ? "directory"
                : "file:\(try Data(contentsOf: URL(fileURLWithPath: path)).base64EncodedString())"
        }
        return entries
    }

    func testTheScriptIsPresent() {
        XCTAssertTrue(FileManager.default.isReadableFile(atPath: scriptURL.path), scriptURL.path)
    }

    func testTheDryRunRemovesNothingAndListsOnlyTheRegularCandidate() throws {
        let before = try snapshot()
        XCTAssertEqual(before.count, protectedNames.count + 3)

        let result = try runScript(["--directory", tree.path, "--list"])

        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(try snapshot(), before, "a dry run must not change the tree")
        let lines = result.output.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains(candidate), result.output)
        for name in protectedNames {
            XCTAssertFalse(lines.contains(name), "\(name) listed:\n\(result.output)")
            XCTAssertFalse(lines.contains("\(name).plist"), "\(name) listed:\n\(result.output)")
        }
        XCTAssertFalse(result.output.contains(symlinkName), result.output)
        XCTAssertFalse(result.output.contains(directoryName), result.output)
        XCTAssertTrue(
            lines.contains { $0.hasPrefix("candidates") && $0.hasSuffix(" 1") }, result.output)
        XCTAssertTrue(result.output.contains("dry run: nothing removed"), result.output)
    }

    func testTheDryRunWithoutListPrintsCountsOnly() throws {
        let before = try snapshot()

        let result = try runScript(["--directory", tree.path])

        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(try snapshot(), before)
        XCTAssertFalse(result.output.contains(candidate), result.output)
    }

    func testApplyWithADirectoryIsRefusedAndChangesNothing() throws {
        let before = try snapshot()

        for arguments in [
            ["--apply", "--directory", tree.path],
            ["--directory", tree.path, "--apply", "--list"],
        ] {
            let result = try runScript(arguments)

            XCTAssertEqual(result.status, 2, result.output)
            XCTAssertTrue(result.output.contains("--apply works only on"), result.output)
            XCTAssertEqual(try snapshot(), before)
        }
    }

    func testUnknownArgumentsAndAMissingDirectoryAreRefused() throws {
        XCTAssertEqual(try runScript(["--bogus"]).status, 2)
        XCTAssertEqual(try runScript(["--directory"]).status, 2)
        XCTAssertEqual(
            try runScript(["--directory", root.appendingPathComponent("missing").path]).status, 2)
    }
}
