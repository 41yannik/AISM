import CryptoKit
import Foundation
import XCTest
@testable import UpdateCheckKit

final class UpdateCheckKitTests: XCTestCase {

    private static let validSHA256 = String(repeating: "a", count: 64)
    private static let validNotesURL = "https://aisessionmonitor.yannik-h-huber.de/releases/0.2.0"
    private static let validDMGURL =
        "https://aisessionmonitor.yannik-h-huber.de/downloads/AISessionMonitor-0.2.0.dmg"

    private func makePayload(
        scheme: Int = 1,
        product: String = UpdateManifestCodec.productID,
        version: String = "0.2.0",
        build: Int = 2,
        sha256: String = UpdateCheckKitTests.validSHA256,
        releaseNotesURL: String = UpdateCheckKitTests.validNotesURL,
        dmgURL: String = UpdateCheckKitTests.validDMGURL
    ) -> UpdateManifestPayload {
        UpdateManifestPayload(
            scheme: scheme,
            product: product,
            version: version,
            build: build,
            sha256: sha256,
            releaseNotesURL: releaseNotesURL,
            dmgURL: dmgURL)
    }

    private func makeSignedData(
        payload: UpdateManifestPayload,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> Data {
        let signed = try UpdateManifestCodec.sign(payload, privateKey: privateKey)
        return try UpdateManifestCodec.encodeSigned(signed)
    }

    // MARK: - Signature and manifest verification

    func testValidSignatureVerifiesAndParsesFields() throws {
        let key = Curve25519.Signing.PrivateKey()
        let data = try makeSignedData(payload: makePayload(), privateKey: key)

        let verified = try UpdateManifestCodec.verify(data, publicKey: key.publicKey)
        XCTAssertEqual(verified.version, SemanticVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(verified.build, 2)
        XCTAssertEqual(verified.sha256, Self.validSHA256)
        XCTAssertEqual(verified.releaseNotesURL.absoluteString, Self.validNotesURL)
        XCTAssertEqual(verified.dmgURL.absoluteString, Self.validDMGURL)
    }

    func testTamperedPayloadFailsClosedWithInvalidSignature() throws {
        let key = Curve25519.Signing.PrivateKey()
        let signed = try UpdateManifestCodec.sign(makePayload(), privateKey: key)
        var tampered = signed
        tampered.payload.dmgURL = "https://aisessionmonitor.yannik-h-huber.de/downloads/evil.dmg"
        let tamperedData = try UpdateManifestCodec.encodeSigned(tampered)

        XCTAssertThrowsError(
            try UpdateManifestCodec.verify(tamperedData, publicKey: key.publicKey)
        ) { error in
            XCTAssertEqual(error as? UpdateManifestError, .invalidSignature)
        }
    }

    func testWrongPublicKeyFailsClosedWithInvalidSignature() throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let otherKey = Curve25519.Signing.PrivateKey()
        let data = try makeSignedData(payload: makePayload(), privateKey: signingKey)

        XCTAssertThrowsError(try UpdateManifestCodec.verify(data, publicKey: otherKey.publicKey)) {
            error in
            XCTAssertEqual(error as? UpdateManifestError, .invalidSignature)
        }
    }

    func testMalformedSignatureEncodingFailsClosed() throws {
        let key = Curve25519.Signing.PrivateKey()
        let signed = SignedUpdateManifest(payload: makePayload(), signature: "not-valid-base64!")
        let data = try UpdateManifestCodec.encodeSigned(signed)

        XCTAssertThrowsError(try UpdateManifestCodec.verify(data, publicKey: key.publicKey)) {
            error in
            XCTAssertEqual(error as? UpdateManifestError, .invalidSignatureEncoding)
        }
    }

    func testSignedPayloadWithDisallowedDownloadHostFailsClosed() throws {
        let key = Curve25519.Signing.PrivateKey()
        let badPayloads = [
            makePayload(dmgURL: "http://aisessionmonitor.yannik-h-huber.de/downloads/a.dmg"),
            makePayload(dmgURL: "https://evil.example/a.dmg"),
            makePayload(dmgURL: "https://aisessionmonitor.yannik-h-huber.de:8443/a.dmg"),
            makePayload(dmgURL: "https://user:pass@aisessionmonitor.yannik-h-huber.de/a.dmg"),
            makePayload(releaseNotesURL: "https://evil.example/notes"),
        ]
        for payload in badPayloads {
            let data = try makeSignedData(payload: payload, privateKey: key)
            XCTAssertThrowsError(try UpdateManifestCodec.verify(data, publicKey: key.publicKey)) {
                error in
                XCTAssertEqual(error as? UpdateManifestError, .invalidURL)
            }
        }
    }

    func testInvalidMetadataFieldsFailClosed() throws {
        let key = Curve25519.Signing.PrivateKey()
        let cases: [(UpdateManifestPayload, UpdateManifestError)] = [
            (makePayload(scheme: 2), .unsupportedScheme),
            (makePayload(product: "com.other.App"), .wrongProduct),
            (makePayload(version: "0.2"), .invalidVersion),
            (makePayload(build: 0), .invalidBuild),
            (makePayload(sha256: "not-a-sha256"), .invalidSHA256),
        ]
        for (payload, expected) in cases {
            let data = try makeSignedData(payload: payload, privateKey: key)
            XCTAssertThrowsError(try UpdateManifestCodec.verify(data, publicKey: key.publicKey)) {
                error in
                XCTAssertEqual(error as? UpdateManifestError, expected)
            }
        }
    }

    func testBase64PublicKeyRoundTrip() {
        let key = Curve25519.Signing.PrivateKey()
        let b64 = key.publicKey.rawRepresentation.base64EncodedString()
        let parsed = UpdateManifestCodec.publicKey(fromBase64: b64)
        XCTAssertEqual(parsed?.rawRepresentation, key.publicKey.rawRepresentation)
        XCTAssertNil(UpdateManifestCodec.publicKey(fromBase64: "short"))
    }

    func testPublicKeyRejectsAllZeroSmallOrderAndNonCanonicalKeys() {
        let rejectedKeys: [[UInt8]] = [
            // All-zero placeholder (order 4)
            [UInt8](repeating: 0x00, count: 32),
            // Order 4 with sign bit set
            [UInt8](repeating: 0x00, count: 31) + [0x80],
            // Identity (order 1)
            [0x01] + [UInt8](repeating: 0x00, count: 31),
            // Order 2
            [0xEC] + [UInt8](repeating: 0xFF, count: 30) + [0x7F],
            // Order 8 (point A, both sign bits)
            [
                0xC7, 0x17, 0x6A, 0x70, 0x3D, 0x4D, 0xD8, 0x4F,
                0xBA, 0x3C, 0x0B, 0x76, 0x0D, 0x10, 0x67, 0x0F,
                0x2A, 0x20, 0x53, 0xFA, 0x2C, 0x39, 0xCC, 0xC6,
                0x4E, 0xC7, 0xFD, 0x77, 0x92, 0xAC, 0x03, 0x7A,
            ],
            [
                0xC7, 0x17, 0x6A, 0x70, 0x3D, 0x4D, 0xD8, 0x4F,
                0xBA, 0x3C, 0x0B, 0x76, 0x0D, 0x10, 0x67, 0x0F,
                0x2A, 0x20, 0x53, 0xFA, 0x2C, 0x39, 0xCC, 0xC6,
                0x4E, 0xC7, 0xFD, 0x77, 0x92, 0xAC, 0x03, 0xFA,
            ],
            // Order 8 (point B)
            [
                0x26, 0xE8, 0x95, 0x8F, 0xC2, 0xB2, 0x27, 0xB0,
                0x45, 0xC3, 0xF4, 0x89, 0xF2, 0xEF, 0x98, 0xF0,
                0xD5, 0xDF, 0xAC, 0x05, 0xD3, 0xC6, 0x33, 0x39,
                0xB1, 0x38, 0x02, 0x88, 0x6D, 0x53, 0xFC, 0x05,
            ],
            // Non-canonical y = p (2^255 - 19)
            [0xED] + [UInt8](repeating: 0xFF, count: 30) + [0x7F],
        ]

        for bytes in rejectedKeys {
            let b64 = Data(bytes).base64EncodedString()
            XCTAssertNil(
                UpdateManifestCodec.publicKey(fromBase64: b64),
                "small-order or non-canonical key must be rejected")
        }

        XCTAssertNotNil(
            UpdateChecker.releasePublicKeyBase64,
            "releasePublicKeyBase64 must be embedded")
        if let embedded = UpdateChecker.releasePublicKeyBase64 {
            XCTAssertNotNil(
                UpdateManifestCodec.publicKey(fromBase64: embedded),
                "embedded releasePublicKeyBase64 must parse as a valid non-small-order key")
        }
        XCTAssertNotNil(
            UpdateChecker.defaultPublicKey,
            "defaultPublicKey must resolve from embedded releasePublicKeyBase64")
    }

    func testWebsiteLatestJSONMatchesManifestSchemaAndVerifiesWithReleaseKey() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let latestURL = repoRoot.appendingPathComponent("website/latest.json")
        let data = try Data(contentsOf: latestURL)

        let decoded = try JSONDecoder().decode(SignedUpdateManifest.self, from: data)
        XCTAssertEqual(decoded.payload.scheme, UpdateManifestCodec.supportedScheme)
        XCTAssertEqual(decoded.payload.product, UpdateManifestCodec.productID)
        XCTAssertNotNil(SemanticVersion(decoded.payload.version))
        XCTAssertGreaterThan(decoded.payload.build, 0)
        XCTAssertTrue(
            UpdateCheckEndpoint.isAllowedBrowserURL(
                try XCTUnwrap(URL(string: decoded.payload.dmgURL))))
        XCTAssertTrue(
            UpdateCheckEndpoint.isAllowedBrowserURL(
                try XCTUnwrap(URL(string: decoded.payload.releaseNotesURL))))

        let embeddedKeyBase64 = try XCTUnwrap(
            UpdateChecker.releasePublicKeyBase64,
            "releasePublicKeyBase64 must be embedded")
        let releasePublicKey = try XCTUnwrap(
            UpdateManifestCodec.publicKey(fromBase64: embeddedKeyBase64),
            "embedded releasePublicKeyBase64 must parse as a valid Ed25519 public key")
        let verified = try UpdateManifestCodec.verify(data, publicKey: releasePublicKey)
        XCTAssertEqual(verified.version, SemanticVersion(decoded.payload.version))
        XCTAssertEqual(verified.build, decoded.payload.build)
        XCTAssertEqual(verified.sha256, decoded.payload.sha256)
        XCTAssertEqual(verified.dmgURL.absoluteString, decoded.payload.dmgURL)
        XCTAssertEqual(verified.releaseNotesURL.absoluteString, decoded.payload.releaseNotesURL)

        let ephemeralKey = Curve25519.Signing.PrivateKey().publicKey
        XCTAssertThrowsError(try UpdateManifestCodec.verify(data, publicKey: ephemeralKey)) {
            error in
            XCTAssertEqual(
                error as? UpdateManifestError, .invalidSignature,
                "website/latest.json must fail closed against an untrusted key")
        }
    }

    // MARK: - Endpoint allowlist

    func testEndpointAllowlistAcceptsOnlyExactHTTPSManifestURL() {
        XCTAssertTrue(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://aisessionmonitor.yannik-h-huber.de/latest.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "http://aisessionmonitor.yannik-h-huber.de/latest.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://evil.example/latest.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://aisessionmonitor.yannik-h-huber.de:443/latest.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://user@aisessionmonitor.yannik-h-huber.de/latest.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://aisessionmonitor.yannik-h-huber.de/other.json")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://aisessionmonitor.yannik-h-huber.de/latest.json?id=123")!))
        XCTAssertFalse(
            UpdateCheckEndpoint.isAllowedManifestURL(
                URL(string: "https://aisessionmonitor.yannik-h-huber.de/latest.json#frag")!))
    }

    // MARK: - Version comparison and checker results

    func testVersionComparisonNewerSameAndOlder() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let manifestData = try makeSignedData(
            payload: makePayload(version: "0.2.0", build: 5), privateKey: key)
        let transport = StubTransport(result: .success((200, manifestData)))
        let checker = UpdateChecker(transport: transport, publicKey: key.publicKey)

        let expectedNotesURL = try XCTUnwrap(URL(string: Self.validNotesURL))
        let expectedDMGURL = try XCTUnwrap(URL(string: Self.validDMGURL))

        // Older semver -> update available.
        let newerSemver = await checker.check(currentVersion: "0.1.9", currentBuild: "99")
        XCTAssertEqual(
            newerSemver,
            .updateAvailable(
                version: "0.2.0",
                build: 5,
                sha256: Self.validSHA256,
                releaseNotesURL: expectedNotesURL,
                dmgURL: expectedDMGURL))

        // Same semver, older build -> update available.
        let newerBuild = await checker.check(currentVersion: "0.2.0", currentBuild: "4")
        XCTAssertEqual(
            newerBuild,
            .updateAvailable(
                version: "0.2.0",
                build: 5,
                sha256: Self.validSHA256,
                releaseNotesURL: expectedNotesURL,
                dmgURL: expectedDMGURL))

        // Same semver and same build -> up to date.
        let same = await checker.check(currentVersion: "0.2.0", currentBuild: "5")
        XCTAssertEqual(same, .upToDate(currentVersion: "0.2.0", currentBuild: 5))

        // Newer local build or semver -> up to date.
        let olderRemoteBuild = await checker.check(currentVersion: "0.2.0", currentBuild: "6")
        XCTAssertEqual(olderRemoteBuild, .upToDate(currentVersion: "0.2.0", currentBuild: 6))

        let olderRemoteSemver = await checker.check(currentVersion: "0.3.0", currentBuild: "1")
        XCTAssertEqual(olderRemoteSemver, .upToDate(currentVersion: "0.3.0", currentBuild: 1))
    }

    func testCheckerFailsClosedOnErrors() async throws {
        let key = Curve25519.Signing.PrivateKey()

        // Unconfigured public key makes zero requests.
        let spy = StubTransport(result: .success((200, Data())))
        let unconfigured = UpdateChecker(transport: spy, publicKey: nil)
        let unconfiguredResult = await unconfigured.check(currentVersion: "0.1.0", currentBuild: "1")
        XCTAssertEqual(unconfiguredResult, .unavailable(.unconfiguredPublicKey))
        XCTAssertEqual(spy.requestedURLs, [])

        // Invalid current version makes zero requests.
        let checker = UpdateChecker(transport: spy, publicKey: key.publicKey)
        let devResult = await checker.check(
            currentVersion: "Entwicklungsbuild", currentBuild: "lokal")
        XCTAssertEqual(devResult, .unavailable(.invalidCurrentVersion))
        XCTAssertEqual(spy.requestedURLs, [])

        // Disallowed endpoint makes zero requests.
        let wrongEndpoint = UpdateChecker(
            transport: spy,
            manifestURL: URL(string: "https://evil.example/latest.json")!,
            publicKey: key.publicKey)
        let endpointResult = await wrongEndpoint.check(currentVersion: "0.1.0", currentBuild: "1")
        XCTAssertEqual(endpointResult, .unavailable(.endpointNotAllowed))
        XCTAssertEqual(spy.requestedURLs, [])

        // Network error.
        let netError = UpdateChecker(
            transport: StubTransport(result: .failure(URLError(.notConnectedToInternet))),
            publicKey: key.publicKey)
        let netResult = await netError.check(currentVersion: "0.1.0", currentBuild: "1")
        XCTAssertEqual(netResult, .unavailable(.networkError))

        // HTTP 503.
        let httpError = UpdateChecker(
            transport: StubTransport(result: .success((503, Data()))),
            publicKey: key.publicKey)
        let httpResult = await httpError.check(currentVersion: "0.1.0", currentBuild: "1")
        XCTAssertEqual(httpResult, .unavailable(.httpError(503)))

        // Tampered JSON signature.
        let otherKey = Curve25519.Signing.PrivateKey()
        let wrongSigData = try makeSignedData(payload: makePayload(), privateKey: otherKey)
        let sigChecker = UpdateChecker(
            transport: StubTransport(result: .success((200, wrongSigData))),
            publicKey: key.publicKey)
        let sigResult = await sigChecker.check(currentVersion: "0.1.0", currentBuild: "1")
        XCTAssertEqual(sigResult, .unavailable(.invalidSignature))
    }

    // MARK: - Ephemeral URLSessionUpdateTransport behavior

    func testTransportRejectsDisallowedURLBeforeRequest() async {
        let transport = URLSessionUpdateTransport(configuration: makeStubbedConfiguration())
        do {
            _ = try await transport.get(URL(string: "http://aisessionmonitor.yannik-h-huber.de/latest.json")!)
            XCTFail("expected endpointNotAllowed")
        } catch let error as UpdateHTTPError {
            XCTAssertEqual(error, .endpointNotAllowed)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testTransportFetchesAllowedManifestWithNeutralHeaders() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let body = try makeSignedData(payload: makePayload(), privateKey: key)

        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let userAgent = request.value(forHTTPHeaderField: "User-Agent")
            XCTAssertEqual(userAgent, URLSessionUpdateTransport.userAgent)
            XCTAssertFalse(userAgent?.contains("CFNetwork") ?? true)
            XCTAssertFalse(userAgent?.contains("Darwin") ?? true)
            XCTAssertFalse(userAgent?.contains("AISessionMonitor") ?? true)
            let acceptLanguage = request.value(forHTTPHeaderField: "Accept-Language") ?? ""
            XCTAssertTrue(
                acceptLanguage.isEmpty,
                "Accept-Language must be suppressed, got \(acceptLanguage)")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, body)
        }
        defer { StubURLProtocol.handler = nil }

        let transport = URLSessionUpdateTransport(configuration: makeStubbedConfiguration())
        let (status, received) = try await transport.get(UpdateCheckEndpoint.manifestURL)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(received, body)
    }

    func testTransportRefusesDisallowedRedirectsViaURLProtocol() async throws {
        let disallowedTargets = [
            "https://evil.example/latest.json",
            "https://aisessionmonitor.yannik-h-huber.de/other.json",
            "https://aisessionmonitor.yannik-h-huber.de/latest.json?track=1",
        ]

        for target in disallowedTargets {
            var requestedURLs: [URL] = []
            StubURLProtocol.handler = { request in
                if let url = request.url {
                    requestedURLs.append(url)
                }
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target])!
                return (response, Data())
            }
            defer { StubURLProtocol.handler = nil }

            let transport = URLSessionUpdateTransport(configuration: makeStubbedConfiguration())
            let (status, body) = try await transport.get(UpdateCheckEndpoint.manifestURL)
            XCTAssertEqual(status, 302, "disallowed redirect to \(target) must not be followed")
            XCTAssertTrue(body.isEmpty)
            XCTAssertEqual(
                requestedURLs, [UpdateCheckEndpoint.manifestURL],
                "transport must never issue a second request to \(target)")
        }
    }

    func testTransportRejectsOversizedBody() async {
        let oversized = Data(repeating: 0x20, count: URLSessionUpdateTransport.maxBodyBytes + 16)
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, oversized)
        }
        defer { StubURLProtocol.handler = nil }

        let transport = URLSessionUpdateTransport(configuration: makeStubbedConfiguration())
        do {
            _ = try await transport.get(UpdateCheckEndpoint.manifestURL)
            XCTFail("expected bodyTooLarge")
        } catch let error as UpdateHTTPError {
            XCTAssertEqual(error, .bodyTooLarge)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    private func makeStubbedConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return config
    }
}

private final class StubTransport: UpdateHTTPTransport, @unchecked Sendable {
    let result: Result<(Int, Data), Error>
    private(set) var requestedURLs: [URL] = []

    init(result: Result<(Int, Data), Error>) {
        self.result = result
    }

    func get(_ url: URL) async throws -> (status: Int, body: Data) {
        requestedURLs.append(url)
        return try result.get()
    }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300...399).contains(response.statusCode),
                let location = response.value(forHTTPHeaderField: "Location"),
                let targetURL = URL(string: location, relativeTo: request.url)?.absoluteURL
            {
                client?.urlProtocol(
                    self, wasRedirectedTo: URLRequest(url: targetURL), redirectResponse: response)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
