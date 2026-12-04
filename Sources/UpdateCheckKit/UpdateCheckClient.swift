import CryptoKit
import Foundation

/// The single fixed HTTPS endpoint for opt-in update checks (ADR-027).
public enum UpdateCheckEndpoint {
    public static let allowedHost = "aisessionmonitor.yannik-h-huber.de"
    public static let manifestPath = "/latest.json"
    public static let manifestURL = URL(string: "https://aisessionmonitor.yannik-h-huber.de/latest.json")!

    /// Only HTTPS to `aisessionmonitor.yannik-h-huber.de` on the default port, exact path
    /// `/latest.json`, without credentials, query, or fragment.
    public static func isAllowedManifestURL(_ url: URL) -> Bool {
        guard isAllowedBrowserURL(url) else { return false }
        return url.path == manifestPath && url.query == nil && url.fragment == nil
    }

    /// Only HTTPS to `aisessionmonitor.yannik-h-huber.de` on the default port, without
    /// embedded credentials. Used to validate manifest download/release links
    /// and to guard `NSWorkspace.shared.open`.
    public static func isAllowedBrowserURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased(),
            host == allowedHost,
            url.port == nil,
            url.user == nil,
            url.password == nil
        else { return false }
        return true
    }
}

/// Single unauthenticated GET transport for `latest.json`. Injected so tests
/// never touch the live network.
public protocol UpdateHTTPTransport: Sendable {
    func get(_ url: URL) async throws -> (status: Int, body: Data)
}

public enum UpdateHTTPError: Error, Equatable, Sendable {
    case endpointNotAllowed
    case notHTTP
    case bodyTooLarge
}

/// Ephemeral URLSession transport for the update manifest: no cookies, no
/// cache, no credential storage, no telemetry headers, bounded response size,
/// and strict redirect refusal outside `UpdateCheckEndpoint.isAllowedManifestURL`.
public final class URLSessionUpdateTransport: NSObject, UpdateHTTPTransport,
    URLSessionTaskDelegate, @unchecked Sendable
{
    public static let timeout: TimeInterval = 10
    public static let maxBodyBytes = 64 * 1024
    public static let userAgent = "AISM-UpdateCheck"

    private let session: URLSession

    public override convenience init() {
        self.init(configuration: .ephemeral)
    }

    init(configuration: URLSessionConfiguration) {
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = Self.userAgent
        headers["Accept-Language"] = ""
        configuration.httpAdditionalHeaders = headers
        // nosemgrep: aism-network-outside-quota-fetcher -- ADR-027 opt-in user-triggered update check
        session = URLSession(configuration: configuration)
        super.init()
    }

    public func get(_ url: URL) async throws -> (status: Int, body: Data) {
        guard UpdateCheckEndpoint.isAllowedManifestURL(url) else {
            throw UpdateHTTPError.endpointNotAllowed
        }
        // nosemgrep: aism-network-outside-quota-fetcher -- ADR-027 opt-in user-triggered update check
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw UpdateHTTPError.notHTTP
        }
        var body = Data()
        for try await byte in bytes {
            if body.count >= Self.maxBodyBytes {
                bytes.task.cancel()
                throw UpdateHTTPError.bodyTooLarge
            }
            body.append(byte)
        }
        return (http.statusCode, body)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let target = request.url,
            UpdateCheckEndpoint.isAllowedManifestURL(target)
        else { return nil }
        return request
    }
}

/// Performs a single user-triggered, Ed25519-verified update check (ADR-027).
public struct UpdateChecker: Sendable {
    /// Base64-encoded 32-byte Ed25519 release public key generated offline with
    /// `scripts/sign-update-manifest.swift --generate-keypair`.
    /// While `nil`, checks fail closed with `.unavailable(.unconfiguredPublicKey)`
    /// without making a network request.
    public static let releasePublicKeyBase64: String? =
        "YDUjEKEIVezOXdAz6iikvhKHQaUdaqKv4AU5GiR6SwM="

    private let transport: UpdateHTTPTransport
    private let manifestURL: URL
    private let publicKey: Curve25519.Signing.PublicKey?

    public init(
        transport: UpdateHTTPTransport = URLSessionUpdateTransport(),
        manifestURL: URL = UpdateCheckEndpoint.manifestURL,
        publicKey: Curve25519.Signing.PublicKey? = UpdateChecker.defaultPublicKey
    ) {
        self.transport = transport
        self.manifestURL = manifestURL
        self.publicKey = publicKey
    }

    public static var defaultPublicKey: Curve25519.Signing.PublicKey? {
        releasePublicKeyBase64.flatMap(UpdateManifestCodec.publicKey(fromBase64:))
    }

    /// Compares the signed remote manifest against the running bundle's
    /// semantic version and integer build number.
    public func check(currentVersion rawVersion: String, currentBuild rawBuild: String) async
        -> UpdateCheckResult
    {
        guard let publicKey else {
            return .unavailable(.unconfiguredPublicKey)
        }
        guard let currentVersion = SemanticVersion(rawVersion),
            let currentBuild = parseBuildNumber(rawBuild)
        else {
            return .unavailable(.invalidCurrentVersion)
        }
        guard UpdateCheckEndpoint.isAllowedManifestURL(manifestURL) else {
            return .unavailable(.endpointNotAllowed)
        }

        let status: Int
        let body: Data
        do {
            (status, body) = try await transport.get(manifestURL)
        } catch let error as UpdateHTTPError {
            switch error {
            case .endpointNotAllowed:
                return .unavailable(.endpointNotAllowed)
            case .notHTTP, .bodyTooLarge:
                return .unavailable(.invalidManifest)
            }
        } catch {
            return .unavailable(.networkError)
        }

        guard status == 200 else {
            return .unavailable(.httpError(status))
        }

        let verified: VerifiedUpdateManifest
        do {
            verified = try UpdateManifestCodec.verify(body, publicKey: publicKey)
        } catch let error as UpdateManifestError {
            switch error {
            case .invalidSignature, .invalidSignatureEncoding:
                return .unavailable(.invalidSignature)
            case .malformedJSON, .unsupportedScheme, .wrongProduct, .invalidVersion,
                .invalidBuild, .invalidSHA256, .invalidURL:
                return .unavailable(.invalidManifest)
            }
        } catch {
            return .unavailable(.invalidManifest)
        }

        if isNewer(
            candidateVersion: verified.version,
            candidateBuild: verified.build,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        ) {
            return .updateAvailable(
                version: verified.version.description,
                build: verified.build,
                sha256: verified.sha256,
                releaseNotesURL: verified.releaseNotesURL,
                dmgURL: verified.dmgURL)
        }
        return .upToDate(currentVersion: currentVersion.description, currentBuild: currentBuild)
    }

    public func isNewer(
        candidateVersion: SemanticVersion,
        candidateBuild: Int,
        currentVersion: SemanticVersion,
        currentBuild: Int
    ) -> Bool {
        if candidateVersion != currentVersion {
            return candidateVersion > currentVersion
        }
        return candidateBuild > currentBuild
    }

    private func parseBuildNumber(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber),
            let value = Int(trimmed), value > 0
        else { return nil }
        return value
    }
}
