import Foundation
import XCTest
@testable import RelayKit

final class WorkspaceRootResolverTests: XCTestCase {
    func testExplicitProviderRootWinsForNestedCWD() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("Sources/Feature", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            WorkspaceRootResolver.resolve(
                cwd: nested.path,
                environment: ["CLAUDE_PROJECT_DIR": root.path]
            ),
            root.standardizedFileURL.path
        )
    }

    func testNearestGitBoundaryIsUsedWithoutProviderEnvironment() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("Sources/Feature", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent(".git"))
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            WorkspaceRootResolver.resolve(cwd: nested.path, environment: [:]),
            root.standardizedFileURL.path
        )
    }

    func testUnrelatedEnvironmentRootIsIgnored() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            WorkspaceRootResolver.resolve(
                cwd: root.path,
                environment: ["CLAUDE_PROJECT_DIR": "/unrelated"]
            ),
            root.standardizedFileURL.path
        )
    }

    /// "/" contains every path, so accepting it as a root would let the
    /// correlation scorer treat every window as a possible match.
    func testFilesystemRootIsNeverAcceptedAsWorkspaceRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            WorkspaceRootResolver.resolve(cwd: root.path, environment: ["CLAUDE_PROJECT_DIR": "/"]),
            root.standardizedFileURL.path,
            "an explicit \"/\" root must be ignored, not adopted")
        XCTAssertNil(WorkspaceRootResolver.resolve(cwd: "/", environment: [:]))

        let data = try JSONSerialization.data(withJSONObject: [
            "cwd": "/tmp/project/Sources",
            "workspace_root": "/",
        ])
        XCTAssertEqual(WorkspaceRootResolver.resolve(fromHookJSON: data), "/tmp/project/Sources")
    }

    func testHookJSONExplicitWorkspaceRootWinsOverCWDFallback() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "cwd": "/tmp/project/Sources",
            "workspace_root": "/tmp/project",
        ])

        XCTAssertEqual(WorkspaceRootResolver.resolve(fromHookJSON: data), "/tmp/project")
    }

    func testHookJSONRejectsWorkspaceRootOutsideCWD() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "cwd": "/tmp/project/Sources",
            "workspace_root": "/tmp/unrelated",
        ])

        XCTAssertEqual(WorkspaceRootResolver.resolve(fromHookJSON: data), "/tmp/project/Sources")
    }
}
