import XCTest
import DomainCore
import AdapterCore
@testable import AccessibilityKit

/// An Electron title names a folder, not where it lives. A bare folder name
/// must never become a workspace root, because a directory of the same name
/// under the home directory says nothing about which folder the window holds.
final class ElectronWorkspaceFallbackTests: XCTestCase {

    private func facts(_ title: String) -> RawWindowFacts {
        RawWindowFacts(
            pid: 1, processStartTimeMicros: nil,
            windowToken: WindowToken(rawValue: "w"), title: title,
            workspacePath: nil, isFocused: false)
    }

    /// `~/Library` exists on every macOS account, which makes it a stable
    /// stand-in for "a same-named folder happens to exist under $HOME".
    func testABareFolderNameIsNeverResolvedAgainstTheHomeDirectory() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var isDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: home.appendingPathComponent("Library").path,
                isDirectory: &isDirectory) && isDirectory.boolValue)

        XCTAssertNil(
            HostAdapters.electronWorkspaceFallback(
                facts("main.swift — Library — Visual Studio Code")))
        XCTAssertNil(HostAdapters.electronWorkspaceFallback(facts("Library")))
    }

    /// A terminal emulator's title is user text; an idle shell showing the
    /// repository path must not outscore the agent's own window.
    func testATerminalEmulatorTitleIsNeverAWorkspaceRoot() {
        let path = "/private/tmp"
        XCTAssertNil(HostAdapters.workspaceFallback(for: .terminalEmulator)(facts(path)))
        XCTAssertEqual(HostAdapters.workspaceFallback(for: .vsCodeFamily)(facts(path)), path)
    }

    func testTheBareFolderNameStaysAProjectName() {
        XCTAssertEqual(
            HostAdapters.electronProjectName(
                from: "main.swift — Library — Visual Studio Code"),
            "Library")
    }

    func testAnAbsolutePathSegmentIsStillAWorkspaceRoot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-electron-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertEqual(
            HostAdapters.electronWorkspaceFallback(
                facts("main.swift — \(directory.path)")),
            directory.path)
    }

    func testATildePathSegmentIsStillAWorkspaceRoot() {
        let expected = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library").path
        XCTAssertEqual(
            HostAdapters.electronWorkspaceFallback(facts("main.swift — ~/Library"))
                .map { URL(fileURLWithPath: $0).standardizedFileURL.path },
            URL(fileURLWithPath: expected).standardizedFileURL.path)
    }

    func testAMissingAbsolutePathIsNotAWorkspaceRoot() {
        XCTAssertNil(
            HostAdapters.electronWorkspaceFallback(
                facts("main.swift — /nonexistent-\(UUID().uuidString)")))
    }

    /// A relative segment never becomes a workspace root, even when it names
    /// a directory relative to this process. The merged window candidate
    /// takes its path from here, so this is what keeps a guessed path out.
    func testARelativePathSegmentIsNotAWorkspaceRoot() {
        XCTAssertNil(
            HostAdapters.electronWorkspaceFallback(
                facts("main.swift — Sources/AppCore")))
        XCTAssertNil(
            HostAdapters.electronWorkspaceFallback(
                facts("main.swift — ./Sources")))
    }

    func testStripsAllSupportedEditorSuffixesInProjectNameAndWorkspaceFallback() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-electron-suffix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let suffixes = [
            "Antigravity",
            "Antigravity IDE",
            "Windsurf",
            "Zed",
            "VSCodium",
            "Cursor",
            "Visual Studio Code",
        ]
        for suffix in suffixes {
            XCTAssertEqual(
                HostAdapters.electronProjectName(from: "main.swift — AISM — \(suffix)"),
                "AISM",
                "electronProjectName should strip \(suffix)")
            XCTAssertEqual(
                HostAdapters.electronWorkspaceFallback(facts("main.swift — \(directory.path) — \(suffix)")),
                directory.path,
                "electronWorkspaceFallback should strip \(suffix)")
        }
    }
}
