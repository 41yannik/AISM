import Foundation
import XCTest
@testable import OTLPKit

final class OTLPCredentialStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-otlp-token-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The first start has no directory yet; both the directory and the file
    /// come up owner-only.
    func testPersistCreatesAnOwnerOnlyDirectoryAndFile() throws {
        let url = directory.appendingPathComponent("otlp-install-token")
        let token = OTLPCredentialStore.makeToken()

        try OTLPCredentialStore.persist(token, at: url)

        XCTAssertEqual(OTLPCredentialStore.load(at: url), token)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
        let directoryAttributes = try FileManager.default
            .attributesOfItem(atPath: directory.path)
        XCTAssertEqual(directoryAttributes[.posixPermissions] as? NSNumber, 0o700)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path),
            ["otlp-install-token"],
            "the temporary file must not stay behind")
    }

    /// The file is created owner-only before the token is written, and a
    /// umask that strips owner bits must not leave it unwritable or read-only.
    func testPersistIsExactlyOwnerOnlyUnderARestrictiveUmask() throws {
        let url = directory.appendingPathComponent("otlp-install-token")
        let token = OTLPCredentialStore.makeToken()

        let previous = umask(0o277)
        defer { umask(previous) }
        try OTLPCredentialStore.persist(token, at: url)

        XCTAssertEqual(OTLPCredentialStore.load(at: url), token)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
    }

    /// A token is tied to one bind: each start replaces the previous value,
    /// and a clean stop takes it away so no reader treats it as live.
    func testPersistReplacesAndInvalidateRemovesTheToken() throws {
        let url = directory.appendingPathComponent("otlp-install-token")
        let first = OTLPCredentialStore.makeToken()
        let second = OTLPCredentialStore.makeToken()
        XCTAssertNotEqual(first, second)
        XCTAssertGreaterThanOrEqual(first.count, 32)

        try OTLPCredentialStore.persist(first, at: url)
        try OTLPCredentialStore.persist(second, at: url)
        XCTAssertEqual(OTLPCredentialStore.load(at: url), second)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)

        OTLPCredentialStore.invalidate(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(OTLPCredentialStore.load(at: url))
    }

    func testLoadRejectsATruncatedToken() throws {
        let url = directory.appendingPathComponent("otlp-install-token")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        try Data("short\n".utf8).write(to: url)

        XCTAssertNil(OTLPCredentialStore.load(at: url))
    }
}
