import CryptoKit
import Foundation
import UIModel
import UpdateCheckKit
import XCTest
@testable import AppKitUI

@MainActor
final class UpdateCheckControllerTests: XCTestCase {

    private static let sha256 = String(repeating: "b", count: 64)
    private static let notesURL = "https://aisessionmonitor.yannik-h-huber.de/releases/0.2.0"
    private static let dmgURL =
        "https://aisessionmonitor.yannik-h-huber.de/downloads/AISessionMonitor-0.2.0.dmg"

    private func makeSignedManifest(version: String, build: Int) throws
        -> (Data, Curve25519.Signing.PublicKey)
    {
        let key = Curve25519.Signing.PrivateKey()
        let payload = UpdateManifestPayload(
            version: version,
            build: build,
            sha256: Self.sha256,
            releaseNotesURL: Self.notesURL,
            dmgURL: Self.dmgURL)
        let signed = try UpdateManifestCodec.sign(payload, privateKey: key)
        return (try UpdateManifestCodec.encodeSigned(signed), key.publicKey)
    }

    private func makeIdentity(version: String = "0.1.0", build: String = "1") -> ProductIdentity {
        ProductIdentity(
            version: version,
            build: build,
            bundleIdentifier: "de.yannik.AISessionMonitor",
            releaseChannel: "Direct Beta")
    }

    func testUpdateAvailableOpensDMGOnPrimaryChoice() async throws {
        let (data, publicKey) = try makeSignedManifest(version: "0.2.0", build: 2)
        let checker = UpdateChecker(
            transport: StaticUpdateTransport(status: 200, body: data),
            publicKey: publicKey)

        var presented: [UpdateCheckAlertContent] = []
        var opened: [URL] = []
        let controller = UpdateCheckController(
            checker: checker,
            currentIdentity: { self.makeIdentity() },
            openBrowserURL: { url in
                opened.append(url)
                return true
            },
            presentAlert: { content in
                presented.append(content)
                return .primary
            })

        let result = await controller.performCheck()
        let expectedNotesURL = try XCTUnwrap(URL(string: Self.notesURL))
        let expectedDMGURL = try XCTUnwrap(URL(string: Self.dmgURL))
        XCTAssertEqual(
            result,
            .updateAvailable(
                version: "0.2.0",
                build: 2,
                sha256: Self.sha256,
                releaseNotesURL: expectedNotesURL,
                dmgURL: expectedDMGURL))
        XCTAssertEqual(presented.count, 1)
        XCTAssertTrue(presented[0].title.contains("0.2.0"))
        XCTAssertTrue(presented[0].message.contains(Self.sha256))
        XCTAssertEqual(opened.map(\.absoluteString), [Self.dmgURL])
    }

    func testUpdateAvailableOpensReleaseNotesOnSecondaryChoice() async throws {
        let (data, publicKey) = try makeSignedManifest(version: "0.2.0", build: 2)
        let checker = UpdateChecker(
            transport: StaticUpdateTransport(status: 200, body: data),
            publicKey: publicKey)

        var opened: [URL] = []
        let controller = UpdateCheckController(
            checker: checker,
            currentIdentity: { self.makeIdentity() },
            openBrowserURL: { url in
                opened.append(url)
                return true
            },
            presentAlert: { _ in .secondary })

        _ = await controller.performCheck()
        XCTAssertEqual(opened.map(\.absoluteString), [Self.notesURL])
    }

    func testUpToDateShowsHonestAlertAndOpensNothing() async throws {
        let (data, publicKey) = try makeSignedManifest(version: "0.1.0", build: 1)
        let checker = UpdateChecker(
            transport: StaticUpdateTransport(status: 200, body: data),
            publicKey: publicKey)

        var presented: [UpdateCheckAlertContent] = []
        var opened: [URL] = []
        let controller = UpdateCheckController(
            checker: checker,
            currentIdentity: { self.makeIdentity(version: "0.1.0", build: "1") },
            openBrowserURL: { url in
                opened.append(url)
                return true
            },
            presentAlert: { content in
                presented.append(content)
                return .primary
            })

        let result = await controller.performCheck()
        XCTAssertEqual(result, .upToDate(currentVersion: "0.1.0", currentBuild: 1))
        XCTAssertEqual(presented.first?.title, "AISessionMonitor ist aktuell")
        XCTAssertTrue(opened.isEmpty)
    }

    func testOpenVerifiedURLRejectsDisallowedHostWithoutOpening() {
        XCTAssertFalse(
            UpdateCheckController.openVerifiedURL(URL(string: "https://evil.example/a.dmg")!))
        XCTAssertFalse(
            UpdateCheckController.openVerifiedURL(
                URL(string: "http://aisessionmonitor.yannik-h-huber.de/a.dmg")!))
    }

    func testPerformCheckGuardsConcurrentReentry() async throws {
        let (data, publicKey) = try makeSignedManifest(version: "0.1.0", build: 1)
        let transport = SuspendingUpdateTransport(status: 200, body: data)
        let checker = UpdateChecker(transport: transport, publicKey: publicKey)

        var presentedCount = 0
        let controller = UpdateCheckController(
            checker: checker,
            currentIdentity: { self.makeIdentity(version: "0.1.0", build: "1") },
            openBrowserURL: { _ in true },
            presentAlert: { _ in
                presentedCount += 1
                return .primary
            })

        let first = Task { @MainActor in
            await controller.performCheck()
        }
        await transport.waitUntilStarted()

        let concurrent = await controller.performCheck()
        XCTAssertNil(concurrent)

        await transport.resume()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, .upToDate(currentVersion: "0.1.0", currentBuild: 1))
        XCTAssertEqual(presentedCount, 1)
        let callCount = await transport.callCount
        XCTAssertEqual(callCount, 1)
    }
}

private struct StaticUpdateTransport: UpdateHTTPTransport {
    let status: Int
    let body: Data

    func get(_ url: URL) async throws -> (status: Int, body: Data) {
        (status, body)
    }
}

private actor SuspendingUpdateTransport: UpdateHTTPTransport {
    let status: Int
    let body: Data
    private(set) var callCount = 0
    private var started = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    func get(_ url: URL) async throws -> (status: Int, body: Data) {
        callCount += 1
        started = true
        startedContinuation?.resume()
        startedContinuation = nil
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
        return (status, body)
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func resume() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}
