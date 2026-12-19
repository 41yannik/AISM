import XCTest
@testable import InstallerKit

final class ProviderVersionCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-version-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testUnchangedExecutableProbesOnceUntilTenMinuteExpiry() throws {
        let executable = directory.appendingPathComponent("codex")
        try Data("wrapper".utf8).write(to: executable)
        var cache = ProviderVersionCache()
        let start = ContinuousClock.now
        var probeCount = 0

        func refresh(minute: Int) -> [String: String] {
            cache.refresh(
                now: start.advanced(by: .seconds(60 * minute)),
                resolve: { $0 == "codex" ? executable.path : nil },
                probe: { path, command in
                    XCTAssertEqual(path, executable.path)
                    XCTAssertEqual(command, "codex")
                    probeCount += 1
                    return "codex \(probeCount)"
                })
        }

        for minute in 0..<10 {
            XCTAssertEqual(refresh(minute: minute), ["codex": "codex 1"])
        }
        XCTAssertEqual(probeCount, 1)
        XCTAssertEqual(refresh(minute: 10), ["codex": "codex 2"])
        XCTAssertEqual(probeCount, 2)
    }

    func testReplacementPathChangeAndRemovalInvalidateImmediately() throws {
        let executable = directory.appendingPathComponent("codex")
        try Data("wrapper".utf8).write(to: executable)
        var cache = ProviderVersionCache()
        let start = ContinuousClock.now
        var resolvedPath: String? = executable.path
        var probeCount = 0

        func refresh(minute: Int) -> [String: String] {
            cache.refresh(
                now: start.advanced(by: .seconds(60 * minute)),
                resolve: { $0 == "codex" ? resolvedPath : nil },
                probe: { _, _ in
                    probeCount += 1
                    return "codex \(probeCount)"
                })
        }

        XCTAssertEqual(refresh(minute: 0), ["codex": "codex 1"])
        let alternate = directory.appendingPathComponent("alternate")
        try FileManager.default.moveItem(at: executable, to: alternate)
        try Data("wrapper".utf8).write(to: executable)
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.linkItem(at: executable, to: alias)
        XCTAssertEqual(refresh(minute: 1), ["codex": "codex 2"])
        resolvedPath = alias.path
        XCTAssertEqual(refresh(minute: 2), ["codex": "codex 3"])

        resolvedPath = nil
        XCTAssertEqual(refresh(minute: 3), [:])
        XCTAssertEqual(probeCount, 3)
        resolvedPath = alias.path
        XCTAssertEqual(refresh(minute: 4), ["codex": "codex 4"])
        XCTAssertEqual(probeCount, 4)
    }

    func testFailedForcedRefreshEvictsVersionAndRetriesNextTick() throws {
        let executable = directory.appendingPathComponent("codex")
        try Data("wrapper".utf8).write(to: executable)
        var cache = ProviderVersionCache()
        let start = ContinuousClock.now
        var probeCount = 0

        func refresh(minute: Int, force: Bool = false) -> [String: String] {
            cache.refresh(
                force: force, now: start.advanced(by: .seconds(60 * minute)),
                resolve: { $0 == "codex" ? executable.path : nil },
                probe: { _, _ in
                    probeCount += 1
                    return probeCount == 2 ? nil : "codex \(probeCount)"
                })
        }

        XCTAssertEqual(refresh(minute: 0), ["codex": "codex 1"])
        XCTAssertEqual(refresh(minute: 1), ["codex": "codex 1"])
        XCTAssertEqual(probeCount, 1)
        XCTAssertEqual(refresh(minute: 2, force: true), [:])
        XCTAssertEqual(probeCount, 2)
        XCTAssertEqual(refresh(minute: 3), ["codex": "codex 3"])
        XCTAssertEqual(refresh(minute: 4), ["codex": "codex 3"])
        XCTAssertEqual(probeCount, 3)
    }
}
