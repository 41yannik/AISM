import XCTest
@testable import DomainCore

final class TimingLogTests: XCTestCase {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-timing-\(UUID().uuidString).tsv")
    }

    func testCreatesOwnerOnlyFileAndStaysSilentWithoutPath() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }

        _ = TimingLog(path: url.path)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        XCTAssertEqual(mode as? NSNumber, 0o600)

        TimingLog(path: nil).record("relay-sent", id: "e1")
    }

    func testWritesOneThreeColumnLinePerRecord() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let log = TimingLog(path: url.path)

        log.record("relay-sent", id: "e1")
        log.record("ui-published", id: "e1")

        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].split(separator: "\t").count, 3)
        XCTAssertTrue(lines[0].hasPrefix("relay-sent\te1\t"))
        XCTAssertTrue(lines[1].hasPrefix("ui-published\te1\t"))
        XCTAssertNotNil(Double(lines[0].split(separator: "\t")[2]))
    }

    func testRejectsValuesThatCouldCreateAContentChannelOrExtraLine() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let log = TimingLog(path: url.path)

        log.record("ui-published", id: "safe-id")
        log.record("payload", id: "secret text")
        log.record("payload\nsecond", id: "safe-id")

        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("ui-published\tsafe-id\t"))
    }

    func testRefusesSymlinkAndLeavesTargetUntouched() throws {
        let target = temporaryURL()
        let link = temporaryURL()
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: target)
        }
        let initial = Data("keep-untouched\n".utf8)
        try initial.write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let log = TimingLog(path: link.path)
        log.record("relay-sent", id: "e1")

        XCTAssertEqual(try Data(contentsOf: target), initial)
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        XCTAssertEqual(mode as? NSNumber, 0o644, "symlink target permissions must not be mutated")
    }
}
