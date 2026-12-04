import Darwin
import XCTest
@testable import InstallerKit

/// Presence detection answers "is this client installed?" without running
/// anything: CLI agents through a resolvable executable, editor-extension
/// agents through their extension directory. Presence never implies that
/// sessions can be observed.
final class ProviderVersionDetectorDetectionTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-detection-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    func testExtensionAgentIsDetectedThroughEveryEditorRoot() throws {
        for root in [".vscode/extensions", ".cursor/extensions", ".windsurf/extensions"] {
            let directory = home.appendingPathComponent(root)
                .appendingPathComponent("saoudrizwan.claude-dev")
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            XCTAssertTrue(
                detected("cline"),
                root)
            try FileManager.default.removeItem(at: directory)
        }
        XCTAssertFalse(
            detected("cline"))
    }

    func testEditorExtensionsResolveThroughTheirIdentifiers() throws {
        for (provider, identifier) in ProviderVersionDetector.editorExtensionIdentifiers {
            let directory = home.appendingPathComponent(".vscode/extensions")
                .appendingPathComponent(identifier)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            XCTAssertTrue(
                detected(provider),
                provider)
            try FileManager.default.removeItem(at: directory)
            XCTAssertFalse(
                detected(provider),
                provider)
        }
    }

    func testPartialIdentifierSuffixDoesNotMatch() throws {
        // A directory whose name merely contains the identifier text must not
        // match: only the complete identifier at the start is authoritative.
        let identifier = try XCTUnwrap(
            ProviderVersionDetector.editorExtensionIdentifiers["cline"])
        let directory = home.appendingPathComponent(".vscode/extensions")
            .appendingPathComponent("other-\(identifier)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        XCTAssertFalse(
            detected("cline"))
    }

    func testFakeMuseExecutableUnderTempHomeIsDetectedAndConfigAloneIsNot() throws {
        let config = home.appendingPathComponent(".config/muse")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        XCTAssertFalse(detected("muse-code"), "a leftover .config/muse is not an install")

        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let muse = bin.appendingPathComponent("muse")
        try Data("#!/bin/sh\necho 1.4.7\n".utf8).write(to: muse)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: muse.path)

        let resolved = ExecutableResolutionPolicy.resolve(
            command: "muse",
            order: ExecutableResolutionPolicy.searchOrder(
                command: "muse", home: home.path, pathEntries: [], extraDirectories: []),
            currentUser: getuid(),
            facts: { ExecutableResolver.candidate(atPath: $0) })
        XCTAssertEqual(resolved, muse.path)
        XCTAssertTrue(
            ProviderVersionDetector.isClientDetected(
                provider: "muse-code", home: home,
                executableLookup: { $0 == "muse" ? resolved : nil }))
    }

    func testConfigurationSignalsAloneNeverProveInstallation() throws {
        for (provider, signals) in ProviderVersionDetector.configHomeSignals {
            for relative in signals {
                let path = home.appendingPathComponent(relative)
                try FileManager.default.createDirectory(
                    at: path.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: path)
                XCTAssertFalse(detected(provider), "\(provider): \(relative)")
                try FileManager.default.removeItem(at: path)
            }
        }
    }

    func testCLICommandLookupIsPresenceOnlyIncludingCline() {
        for (provider, command) in ProviderVersionDetector.cliCommands {
            var lookedUp: [String] = []
            XCTAssertTrue(
                ProviderVersionDetector.isClientDetected(
                    provider: provider, home: home,
                    executableLookup: {
                        lookedUp.append($0); return "/owned/nonexistent/failed-version-client"
                    }))
            XCTAssertEqual(lookedUp, [command])
            XCTAssertFalse(detected(provider))
        }
        XCTAssertEqual(ProviderVersionDetector.cliCommands["cline"], "cline")
    }

    func testVersionedExtensionDirectoriesAcrossProvidersAndEditorRoots() throws {
        for (provider, identifier) in ProviderVersionDetector.editorExtensionIdentifiers {
            for root in [".vscode/extensions", ".cursor/extensions", ".windsurf/extensions"] {
                for suffix in [
                    "1.2.3", "0.0.0", "1.2.3-darwin-arm64", "1.2.3-linux-x64",
                    "1.2.3-win32-x64", "1.2.3-web", "1.2.3-alpine-arm64",
                ] {
                    let directory = home.appendingPathComponent(root)
                        .appendingPathComponent(identifier + "-" + suffix)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    XCTAssertTrue(detected(provider), directory.lastPathComponent)
                    try FileManager.default.removeItem(at: directory)
                }
            }
        }
    }

    func testExtensionLookalikesInvalidVersionsAndNonDirectoriesAreRejected() throws {
        let identifier = try XCTUnwrap(ProviderVersionDetector.editorExtensionIdentifiers["cline"])
        let root = home.appendingPathComponent(".vscode/extensions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in [
            "other-" + identifier, identifier + "-", identifier + "-1.2",
            identifier + "-01.2.3", identifier + "-1.2.3.4", identifier + "-1.2.3-01",
            identifier + "-1.2.3+", identifier + "-1.2.3-darwin-mips",
            identifier + "-1.2.3-imaginary-x64", identifier + "-1.2.3-beta.1",
            identifier + "-1.2.3+build.7",
        ] {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            XCTAssertFalse(detected("cline"), name)
            try FileManager.default.removeItem(at: directory)
        }
        let candidate = root.appendingPathComponent(identifier)
        try Data("not an extension directory".utf8).write(to: candidate)
        XCTAssertFalse(detected("cline"))
        try FileManager.default.removeItem(at: candidate)
        let target = home.appendingPathComponent("foreign-directory")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: candidate, withDestinationURL: target)
        XCTAssertFalse(detected("cline"))
        try FileManager.default.removeItem(at: candidate)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: target)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent(identifier),
            withIntermediateDirectories: false)
        XCTAssertFalse(detected("cline"), "symlink extension roots are not authoritative")
    }

    func testUnknownProviderDoesNotEvenLookupAnExecutable() {
        XCTAssertFalse(
            ProviderVersionDetector.isClientDetected(
                provider: "no-such-client", home: home,
                executableLookup: { _ in
                    XCTFail("unknown provider must not query host"); return "/foreign"
                }))
    }

    private func detected(_ provider: String) -> Bool {
        ProviderVersionDetector.isClientDetected(provider: provider, home: home, executableLookup: { _ in nil })
    }
}
