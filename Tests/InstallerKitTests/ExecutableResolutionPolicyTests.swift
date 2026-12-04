import Darwin
import XCTest
@testable import InstallerKit

/// A provider CLI AISM runs must be the provider's own file, not a binary
/// planted in a shared user directory ahead of it (X1 finding 2).
final class ExecutableResolutionPolicyTests: XCTestCase {

    private typealias Policy = ExecutableResolutionPolicy
    private let me: uid_t = 501
    private let home = "/Users/me"

    private func file(
        owner: uid_t = 501, mode: UInt16 = 0o755,
        kind: Policy.EntryFacts.Kind = .regularFile
    ) -> Policy.EntryFacts {
        .init(kind: kind, ownerID: owner, groupID: 20, mode: mode)
    }

    private func dir(owner: uid_t = 501, group: gid_t = 20, mode: UInt16 = 0o755) -> Policy.EntryFacts {
        .init(kind: .directory, ownerID: owner, groupID: group, mode: mode)
    }

    private func candidate(
        file f: Policy.EntryFacts? = nil, directory d: Policy.EntryFacts? = nil,
        fileDirectory fd: Policy.EntryFacts? = nil, executable: Bool = true
    ) -> Policy.Candidate {
        .init(
            file: f ?? file(), directory: d ?? dir(), fileDirectory: fd ?? d ?? dir(),
            isExecutable: executable)
    }

    // MARK: Order

    func testTheProvidersOwnDirectoryComesFirstThenPathThenTheSharedLocations() {
        let order = Policy.searchOrder(
            command: "mimo", home: home,
            pathEntries: ["/usr/bin", "/bin"],
            extraDirectories: ["/opt/homebrew/bin", ".local/bin", ".mimocode/bin"])
        XCTAssertEqual(
            order,
            [
                "/Users/me/.mimocode/bin", "/usr/bin", "/bin", "/opt/homebrew/bin",
                "/Users/me/.local/bin",
            ])
    }

    func testEveryCatalogedProviderHasItsOwnDirectoryFirst() {
        let expected = [
            "grok": "/Users/me/.grok/bin", "kimi": "/Users/me/.kimi-code/bin",
            "codex": "/Users/me/.codex/bin", "opencode": "/Users/me/.opencode/bin",
            "mimo": "/Users/me/.mimocode/bin", "claude": "/Users/me/.claude/local",
            "muse": "/Users/me/.local/bin",
        ]
        for (command, directory) in expected {
            let order = Policy.searchOrder(
                command: command, home: home, pathEntries: ["/usr/bin"], extraDirectories: [".local/bin"])
            XCTAssertEqual(order.first, directory, command)
        }
        XCTAssertEqual(
            Policy.searchOrder(
                command: "node", home: home, pathEntries: [], extraDirectories: ["/usr/local/bin"]),
            ["/usr/local/bin"], "a command without a provider directory starts with the shared list")
    }

    /// `.local/bin` is already a shared search path. Muse still pins it first,
    /// so the launcher's install directory wins over PATH and the later copy.
    func testMusePinsItsInstallDirectoryFirst() {
        let order = Policy.searchOrder(
            command: "muse", home: home,
            pathEntries: ["/usr/bin", "/bin"],
            extraDirectories: ["/opt/homebrew/bin", ".local/bin", ".npm-global/bin"])
        XCTAssertEqual(
            order,
            [
                "/Users/me/.local/bin", "/usr/bin", "/bin",
                "/opt/homebrew/bin", "/Users/me/.npm-global/bin",
            ])
    }

    func testEmptyAndRelativePathEntriesAreSkipped() {
        let order = Policy.searchOrder(
            command: "grok", home: home,
            pathEntries: ["", ".", "bin", "../x", "/usr/bin", ""],
            extraDirectories: [])
        XCTAssertEqual(order, ["/Users/me/.grok/bin", "/usr/bin"])
    }

    // MARK: Resolution

    private func resolve(
        _ command: String = "mimo", order: [String],
        facts: [String: Policy.Candidate]
    ) -> String? {
        Policy.resolve(command: command, order: order, currentUser: me, facts: { facts[$0] })
    }

    func testAShadowingBinaryInASharedDirectoryLosesToTheProviderDirectory() {
        let order = Policy.searchOrder(
            command: "mimo", home: home, pathEntries: [], extraDirectories: [".local/bin", ".mimocode/bin"])
        let both = ["/Users/me/.local/bin/mimo": candidate(), "/Users/me/.mimocode/bin/mimo": candidate()]
        XCTAssertEqual(resolve(order: order, facts: both), "/Users/me/.mimocode/bin/mimo")
        // Without the provider's own install the shared location still works.
        XCTAssertEqual(
            resolve(order: order, facts: ["/Users/me/.local/bin/mimo": candidate()]),
            "/Users/me/.local/bin/mimo")
    }

    func testAnUnsafeProviderFileFallsThroughToTheNextSafeOne() {
        let order = ["/Users/me/.mimocode/bin", "/Users/me/.local/bin"]
        let facts = [
            "/Users/me/.mimocode/bin/mimo": candidate(file: file(mode: 0o777)),
            "/Users/me/.local/bin/mimo": candidate(),
        ]
        XCTAssertEqual(resolve(order: order, facts: facts), "/Users/me/.local/bin/mimo")
    }

    func testFileRules() {
        func accepted(_ c: Policy.Candidate) -> Bool { Policy.accepts(c, currentUser: me) }
        XCTAssertTrue(accepted(candidate()))
        XCTAssertTrue(accepted(candidate(file: file(owner: 0))), "root owns system tools")
        XCTAssertFalse(accepted(candidate(file: file(mode: 0o757))), "world writable")
        XCTAssertFalse(accepted(candidate(file: file(mode: 0o775))), "group writable")
        XCTAssertFalse(accepted(candidate(file: file(owner: 502))), "another user's file")
        XCTAssertFalse(accepted(candidate(executable: false)), "not executable")
        XCTAssertFalse(accepted(candidate(file: file(kind: .directory))), "symlink to a directory")
        XCTAssertFalse(accepted(candidate(file: file(kind: .other))), "symlink to a device or socket")
    }

    func testDirectoryRules() {
        func accepted(_ d: Policy.EntryFacts) -> Bool {
            Policy.accepts(candidate(directory: d), currentUser: me)
        }
        XCTAssertTrue(accepted(dir()))
        XCTAssertTrue(accepted(dir(owner: 0, group: 0)), "/usr/local/bin is root's")
        XCTAssertFalse(accepted(dir(mode: 0o757)), "world writable")
        XCTAssertFalse(accepted(dir(group: 20, mode: 0o775)), "group writable (staff)")
        XCTAssertFalse(accepted(dir(owner: 502)), "another user's directory")
        XCTAssertTrue(
            accepted(dir(group: Policy.adminGroupID, mode: 0o775)),
            "Homebrew's /opt/homebrew/bin is writable by group admin")
        XCTAssertFalse(accepted(dir(owner: 502, group: Policy.adminGroupID, mode: 0o775)))
    }

    /// An npm bin directory holds symlinks into the package: both the link's
    /// directory and the target's directory must be safe.
    func testSymlinkChainChecksTheTargetsDirectoryToo() {
        let safe = candidate(directory: dir(), fileDirectory: dir())
        let unsafeTarget = candidate(directory: dir(), fileDirectory: dir(mode: 0o777))
        XCTAssertTrue(Policy.accepts(safe, currentUser: me))
        XCTAssertFalse(Policy.accepts(unsafeTarget, currentUser: me))
    }

    func testACommandWithASlashOrNoNameIsNeverSearched() {
        let facts = ["/a/../etc/x": candidate(), "/a/": candidate()]
        XCTAssertNil(resolve("../etc/x", order: ["/a"], facts: facts))
        XCTAssertNil(resolve("", order: ["/a"], facts: facts))
    }

    // MARK: Runtime of an env script

    func testEnvShebangNamesItsRuntime() {
        let table: [(String, String?)] = [
            ("#!/usr/bin/env node", "node"),
            ("#!/usr/bin/env -S node --no-warnings", "node"),
            ("#! /usr/bin/env python3", "python3"),
            ("#!/usr/bin/env FOO=1 bun", "bun"),
            ("#!/bin/sh", nil),
            ("#!/usr/local/bin/node", nil),
            ("#!/usr/bin/env /tmp/evil", nil),
            ("#!/usr/bin/env", nil),
            ("echo hi", nil),
        ]
        for (line, expected) in table {
            XCTAssertEqual(Policy.envRuntime(fromShebang: line), expected, line)
        }
    }

    func testChildPathHoldsOnlyTheVettedDirectoriesAndTheSystem() {
        XCTAssertEqual(
            Policy.childPath(executableDirectory: "/Users/me/.grok/bin", runtimeDirectories: []),
            "/Users/me/.grok/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        XCTAssertEqual(
            Policy.childPath(
                executableDirectory: "/Users/me/.npm-global/bin",
                runtimeDirectories: ["/usr/local/bin", "/usr/bin"]),
            "/Users/me/.npm-global/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
    }

    // MARK: Against the real filesystem

    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-resolve-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func directory(_ name: String, mode: Int = 0o755) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    @discardableResult
    private func tool(
        _ name: String, in directory: URL, mode: Int = 0o755,
        contents: String = "#!/bin/sh\necho 1\n"
    ) throws -> String {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url.path
    }

    private func withPath(_ value: String, _ body: () throws -> Void) rethrows {
        let previous = getenv("PATH").map { String(cString: $0) }
        setenv("PATH", value, 1)
        defer {
            if let previous { setenv("PATH", previous, 1) } else { unsetenv("PATH") }
        }
        try body()
    }

    func testLiveLookupSkipsAWorldWritableFileAndAnUnsafeDirectory() throws {
        let planted = try directory("planted")
        let loose = try directory("loose", mode: 0o777)
        let good = try directory("good")
        try tool("aism-pick", in: planted, mode: 0o777)
        try tool("aism-pick", in: loose)
        let expected = try tool("aism-pick", in: good)
        withPath([planted.path, loose.path, good.path].joined(separator: ":")) {
            XCTAssertEqual(ProviderVersionDetector.executablePath(named: "aism-pick"), expected)
        }
    }

    func testLiveLookupIgnoresEmptyAndRelativePathEntries() throws {
        let good = try directory("good")
        let expected = try tool("aism-pick", in: good)
        let originalDirectory = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(good.path)
        defer { FileManager.default.changeCurrentDirectoryPath(originalDirectory) }
        withPath(":.:bin:" + good.path) {
            XCTAssertEqual(ProviderVersionDetector.executablePath(named: "aism-pick"), expected)
        }
        // The working directory alone never resolves.
        withPath("") {
            XCTAssertNil(ProviderVersionDetector.executablePath(named: "aism-pick"))
        }
    }

    func testLiveLookupFollowsASymlinkAndRejectsOneToANonRegularFile() throws {
        let bin = try directory("bin")
        let lib = try directory("lib")
        let target = try tool("real-tool", in: lib)
        try FileManager.default.createSymbolicLink(
            atPath: bin.appendingPathComponent("aism-link").path, withDestinationPath: target)
        try FileManager.default.createSymbolicLink(
            atPath: bin.appendingPathComponent("aism-dirlink").path, withDestinationPath: lib.path)
        try FileManager.default.createSymbolicLink(
            atPath: bin.appendingPathComponent("aism-loop").path, withDestinationPath: "aism-loop")
        withPath(bin.path) {
            XCTAssertEqual(
                ProviderVersionDetector.executablePath(named: "aism-link"),
                bin.appendingPathComponent("aism-link").path)
            XCTAssertNil(ProviderVersionDetector.executablePath(named: "aism-dirlink"))
            XCTAssertNil(ProviderVersionDetector.executablePath(named: "aism-loop"))
        }
    }

    func testChildPathForAnEnvScriptAddsOnlyTheVettedRuntimeDirectory() throws {
        let cli = try directory("cli")
        let runtimeDirectory = try directory("runtime")
        let planted = try directory("planted", mode: 0o777)
        try tool("aism-runtime", in: runtimeDirectory)
        try tool("aism-runtime", in: planted)
        let script = try tool("aism-cli", in: cli, contents: "#!/usr/bin/env aism-runtime\n")
        withPath([planted.path, runtimeDirectory.path].joined(separator: ":")) {
            let path = ProviderVersionDetector.executionEnvironment(executablePath: script)["PATH"]
            XCTAssertEqual(
                path, "\(cli.path):\(runtimeDirectory.path):/usr/bin:/bin:/usr/sbin:/sbin")
        }
        let native = try tool("aism-native", in: cli)
        withPath(planted.path) {
            XCTAssertEqual(
                ProviderVersionDetector.executionEnvironment(executablePath: native)["PATH"],
                "\(cli.path):/usr/bin:/bin:/usr/sbin:/sbin")
        }
    }
}
