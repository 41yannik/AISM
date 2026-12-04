import XCTest
import AccountKit

/// The credential-file check reads metadata only; fingerprint and
/// modification time come from the same `stat`.
final class CredentialFileMetadataTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-credential-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testMissingFileHasNoMetadata() {
        XCTAssertNil(CredentialFileMetadata(path: directory.appendingPathComponent("none").path))
    }

    func testModificationTimeAndFingerprintFollowTheFile() throws {
        let url = directory.appendingPathComponent("auth.json")
        try Data("{}".utf8).write(to: url)
        let written = Date(timeIntervalSince1970: 1_790_000_000.25)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: url.path)
        let before = try XCTUnwrap(CredentialFileMetadata(path: url.path))
        XCTAssertEqual(
            before.modified.timeIntervalSince1970, written.timeIntervalSince1970,
            accuracy: 0.001)
        XCTAssertEqual(before.size, 2)
        XCTAssertEqual(
            before.fingerprint,
            "\(before.inode)-2-\(before.modifiedSeconds).\(before.modifiedNanoseconds)")

        try Data("{\"x\":1}".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: written.addingTimeInterval(60)], ofItemAtPath: url.path)
        let after = try XCTUnwrap(CredentialFileMetadata(path: url.path))
        XCTAssertNotEqual(after.fingerprint, before.fingerprint)
        XCTAssertGreaterThan(after.modified, before.modified)
    }
}
