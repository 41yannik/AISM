import Darwin
import XCTest
@testable import InstallerKit

final class OwnerOnlyModesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnerOnlyModesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String, mode: mode_t) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("token = \"x\"\n".utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, mode), 0)
        return url
    }

    private func mode(_ url: URL) throws -> Int {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        return try XCTUnwrap(value as? NSNumber).intValue
    }

    func testAnAbsentPathCountsAsOwnerOnly() {
        let missing = root.appendingPathComponent("absent.toml")
        XCTAssertEqual(OwnerOnlyModes.ensure(missing, kind: .file, repair: true), .ownerOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testRepairNarrowsAWideFileToItsOwnerBits() throws {
        let url = try file("config.toml", mode: 0o664)
        XCTAssertEqual(OwnerOnlyModes.ensure(url, kind: .file, repair: true), .repaired)
        XCTAssertEqual(try mode(url), 0o600)
    }

    func testRepairNarrowsAWideDirectoryToItsOwnerBits() throws {
        let directory = root.appendingPathComponent("codex")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(directory.path, 0o755), 0)
        XCTAssertEqual(OwnerOnlyModes.ensure(directory, kind: .directory, repair: true), .repaired)
        XCTAssertEqual(try mode(directory), 0o700)
    }

    func testWithoutRepairAWideFileIsReportedAndLeftAlone() throws {
        let url = try file("config.toml", mode: 0o644)
        XCTAssertEqual(OwnerOnlyModes.ensure(url, kind: .file, repair: false), .unsafe)
        XCTAssertEqual(try mode(url), 0o644)
    }

    func testAnOwnerOnlyFilePassesWithoutAChange() throws {
        let url = try file("config.toml", mode: 0o400)
        XCTAssertEqual(OwnerOnlyModes.ensure(url, kind: .file, repair: false), .ownerOnly)
        XCTAssertEqual(try mode(url), 0o400)
    }

    func testAForeignOwnerFails() throws {
        let url = try file("config.toml", mode: 0o600)
        XCTAssertEqual(
            OwnerOnlyModes.ensure(url, kind: .file, repair: true, owner: getuid() &+ 1), .unsafe)
    }

    func testADirectoryWhereAFileBelongsFails() throws {
        let url = root.appendingPathComponent("config.toml")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertEqual(OwnerOnlyModes.ensure(url, kind: .file, repair: true), .unsafe)
    }

    /// `O_NONBLOCK` keeps the open from waiting for a writer; the type check
    /// then refuses the FIFO.
    func testAFIFOWhereAFileBelongsFailsWithoutBlocking() throws {
        let url = root.appendingPathComponent("hooks.json")
        XCTAssertEqual(mkfifo(url.path, 0o644), 0)
        XCTAssertEqual(OwnerOnlyModes.ensure(url, kind: .file, repair: true), .unsafe)
    }

    /// A symlink chain is resolved: the final target is narrowed and both
    /// links stay links.
    func testALinkChainIsResolvedToItsFinalTarget() throws {
        let target = try file("dotfiles-config.toml", mode: 0o644)
        let middle = root.appendingPathComponent("middle.toml")
        let link = root.appendingPathComponent("config.toml")
        try FileManager.default.createSymbolicLink(at: middle, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: middle)

        XCTAssertEqual(OwnerOnlyModes.ensure(link, kind: .file, repair: true), .repaired)
        XCTAssertEqual(try mode(target), 0o600)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.path), middle.path)
    }

    // MARK: write

    /// Pin: the file is owner-only whatever the umask allows, and no
    /// temporary file stays behind.
    func testWriteCreatesAnOwnerOnlyFileUnderAWideUmask() throws {
        let url = root.appendingPathComponent("codex/config.toml")
        let previous = umask(0)
        defer { umask(previous) }
        try OwnerOnlyModes.write(Data("token = \"y\"\n".utf8), to: url)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path),
            ["config.toml"])
    }

    /// A dotfile setup keeps its link: the new content lands in the target,
    /// which comes out owner-only.
    func testWriteGoesThroughALinkAndKeepsIt() throws {
        let target = try file("dotfiles-config.toml", mode: 0o644)
        let link = root.appendingPathComponent("config.toml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try OwnerOnlyModes.write(Data("token = \"y\"\n".utf8), to: link)

        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(try Data(contentsOf: target), Data("token = \"y\"\n".utf8))
        XCTAssertEqual(try mode(target), 0o600)
    }

    func testWriteRefusesADanglingLinkAndLeavesIt() throws {
        let link = root.appendingPathComponent("config.toml")
        let missing = root.appendingPathComponent("gone.toml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)

        XCTAssertThrowsError(try OwnerOnlyModes.write(Data("x".utf8), to: link)) {
            XCTAssertEqual($0 as? OwnerOnlyModes.WriteError, .unsafeTarget)
        }
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.path), missing.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testWriteRefusesALinkToAForeignOwnedTarget() throws {
        let target = try file("dotfiles-config.toml", mode: 0o600)
        let link = root.appendingPathComponent("config.toml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertThrowsError(
            try OwnerOnlyModes.write(Data("x".utf8), to: link, owner: getuid() &+ 1)
        ) {
            XCTAssertEqual($0 as? OwnerOnlyModes.WriteError, .unsafeTarget)
        }
        XCTAssertEqual(try Data(contentsOf: target), Data("token = \"x\"\n".utf8))
    }

    func testWriteRefusesNonRegularTargetsAndForeignOwnedRegularFiles() throws {
        let foreignFile = try file("foreign.json", mode: 0o600)
        XCTAssertThrowsError(
            try OwnerOnlyModes.write(Data("new".utf8), to: foreignFile, owner: getuid() &+ 1)
        ) {
            XCTAssertEqual($0 as? OwnerOnlyModes.WriteError, .unsafeTarget)
        }
        XCTAssertEqual(try Data(contentsOf: foreignFile), Data("token = \"x\"\n".utf8))

        let directory = root.appendingPathComponent("dir-target")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertThrowsError(
            try OwnerOnlyModes.write(Data("new".utf8), to: directory)
        ) {
            XCTAssertEqual($0 as? OwnerOnlyModes.WriteError, .unsafeTarget)
        }

        let fifo = root.appendingPathComponent("fifo-target")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertThrowsError(
            try OwnerOnlyModes.write(Data("new".utf8), to: fifo)
        ) {
            XCTAssertEqual($0 as? OwnerOnlyModes.WriteError, .unsafeTarget)
        }
    }

    func testWriteRespectsExplicitOwnerOnlyModeUnderWideUmask() throws {
        let script = root.appendingPathComponent("hooks/TaskStart")
        let previous = umask(0o022)
        defer { umask(previous) }
        try OwnerOnlyModes.write(Data("#!/bin/sh\n".utf8), to: script, mode: 0o700)
        XCTAssertEqual(try mode(script), 0o700)
    }
}
