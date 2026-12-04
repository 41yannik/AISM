import CryptoKit
import Foundation

/// Strictly parsed `major.minor.patch` semantic version.
public struct SemanticVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `major.minor.patch` with non-negative ASCII decimal components
    /// and no leading/trailing garbage.
    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                let value = Int(part), value >= 0
            else {
                return nil
            }
            values.append(value)
        }
        self.major = values[0]
        self.minor = values[1]
        self.patch = values[2]
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Signed release metadata served at `https://aisessionmonitor.yannik-h-huber.de/latest.json`.
public struct UpdateManifestPayload: Codable, Equatable, Sendable {
    public var scheme: Int
    public var product: String
    public var version: String
    public var build: Int
    public var sha256: String
    public var releaseNotesURL: String
    public var dmgURL: String

    public init(
        scheme: Int = UpdateManifestCodec.supportedScheme,
        product: String = UpdateManifestCodec.productID,
        version: String,
        build: Int,
        sha256: String,
        releaseNotesURL: String,
        dmgURL: String
    ) {
        self.scheme = scheme
        self.product = product
        self.version = version
        self.build = build
        self.sha256 = sha256
        self.releaseNotesURL = releaseNotesURL
        self.dmgURL = dmgURL
    }
}

/// JSON envelope combining the release payload with its base64-encoded Ed25519
/// signature over the canonical JSON encoding of `payload`.
public struct SignedUpdateManifest: Codable, Equatable, Sendable {
    public var payload: UpdateManifestPayload
    public var signature: String

    public init(payload: UpdateManifestPayload, signature: String) {
        self.payload = payload
        self.signature = signature
    }
}

/// Verified release metadata after cryptographic signature and field checks.
public struct VerifiedUpdateManifest: Equatable, Sendable {
    public let version: SemanticVersion
    public let build: Int
    public let sha256: String
    public let releaseNotesURL: URL
    public let dmgURL: URL

    public init(
        version: SemanticVersion,
        build: Int,
        sha256: String,
        releaseNotesURL: URL,
        dmgURL: URL
    ) {
        self.version = version
        self.build = build
        self.sha256 = sha256
        self.releaseNotesURL = releaseNotesURL
        self.dmgURL = dmgURL
    }
}

public enum UpdateManifestError: Error, Equatable, Sendable {
    case malformedJSON
    case invalidSignatureEncoding
    case invalidSignature
    case unsupportedScheme
    case wrongProduct
    case invalidVersion
    case invalidBuild
    case invalidSHA256
    case invalidURL
}

/// Canonical signing and fail-closed verification for `latest.json` manifests.
public enum UpdateManifestCodec {
    public static let supportedScheme = 1
    public static let productID = "de.yannik.AISessionMonitor"

    /// Deterministic UTF-8 JSON representation of `payload` used as the signed
    /// message for Ed25519.
    public static func canonicalData(for payload: UpdateManifestPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    /// Signs a manifest payload using an Ed25519 private key. Used by release
    /// tooling and tests; the shipping app only ever verifies.
    public static func sign(
        _ payload: UpdateManifestPayload,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> SignedUpdateManifest {
        let message = try canonicalData(for: payload)
        let signature = try privateKey.signature(for: message)
        return SignedUpdateManifest(payload: payload, signature: signature.base64EncodedString())
    }

    /// Encodes a signed manifest as pretty-printed JSON for hosting.
    public static func encodeSigned(_ manifest: SignedUpdateManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(manifest)
    }

    /// Decodes, verifies the Ed25519 signature, and validates every field of a
    /// signed manifest. Fails closed on any mismatch or malformed field.
    public static func verify(
        _ data: Data,
        publicKey: Curve25519.Signing.PublicKey,
        expectedProduct: String = productID
    ) throws -> VerifiedUpdateManifest {
        let signed: SignedUpdateManifest
        do {
            signed = try JSONDecoder().decode(SignedUpdateManifest.self, from: data)
        } catch {
            throw UpdateManifestError.malformedJSON
        }

        guard let signatureData = Data(base64Encoded: signed.signature),
            signatureData.count == 64
        else {
            throw UpdateManifestError.invalidSignatureEncoding
        }

        let canonical = try canonicalData(for: signed.payload)
        guard publicKey.isValidSignature(signatureData, for: canonical) else {
            throw UpdateManifestError.invalidSignature
        }

        let payload = signed.payload
        guard payload.scheme == supportedScheme else {
            throw UpdateManifestError.unsupportedScheme
        }
        guard payload.product == expectedProduct else {
            throw UpdateManifestError.wrongProduct
        }
        guard let version = SemanticVersion(payload.version) else {
            throw UpdateManifestError.invalidVersion
        }
        guard payload.build > 0 else {
            throw UpdateManifestError.invalidBuild
        }
        guard isValidSHA256(payload.sha256) else {
            throw UpdateManifestError.invalidSHA256
        }
        guard let releaseNotesURL = URL(string: payload.releaseNotesURL),
            UpdateCheckEndpoint.isAllowedBrowserURL(releaseNotesURL),
            let dmgURL = URL(string: payload.dmgURL),
            UpdateCheckEndpoint.isAllowedBrowserURL(dmgURL)
        else {
            throw UpdateManifestError.invalidURL
        }

        return VerifiedUpdateManifest(
            version: version,
            build: payload.build,
            sha256: payload.sha256.lowercased(),
            releaseNotesURL: releaseNotesURL,
            dmgURL: dmgURL)
    }

    /// Parses a base64-encoded 32-byte raw Ed25519 public key, rejecting
    /// all-zero, small-order, and non-canonical placeholder encodings.
    public static func publicKey(fromBase64 base64: String) -> Curve25519.Signing.PublicKey? {
        let trimmed = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: trimmed), raw.count == 32 else { return nil }
        guard !isSmallOrderOrNonCanonicalEd25519PublicKey(raw) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    /// Rejects the 8 Ed25519 small-order points (including all-zero and
    /// identity) in both sign-bit variants, as well as non-canonical y >= p.
    private static func isSmallOrderOrNonCanonicalEd25519PublicKey(_ raw: Data) -> Bool {
        guard raw.count == 32 else { return true }
        var yBytes = [UInt8](raw)
        yBytes[31] &= 0x7F

        // Non-canonical encoding: y >= p = 2^255 - 19 (0xed followed by 30x 0xff, 0x7f).
        if yBytes[31] == 0x7F && yBytes[1..<31].allSatisfy({ $0 == 0xFF }) && yBytes[0] >= 0xED {
            return true
        }

        let smallOrderYCoordinates: [[UInt8]] = [
            // Order 4 (y = 0, covers all-zero placeholder and 0x00...0x80)
            [UInt8](repeating: 0x00, count: 32),
            // Order 1 / identity (y = 1)
            [0x01] + [UInt8](repeating: 0x00, count: 31),
            // Order 2 (y = p - 1 = 2^255 - 20)
            [0xEC] + [UInt8](repeating: 0xFF, count: 30) + [0x7F],
            // Order 8 (point A)
            [
                0xC7, 0x17, 0x6A, 0x70, 0x3D, 0x4D, 0xD8, 0x4F,
                0xBA, 0x3C, 0x0B, 0x76, 0x0D, 0x10, 0x67, 0x0F,
                0x2A, 0x20, 0x53, 0xFA, 0x2C, 0x39, 0xCC, 0xC6,
                0x4E, 0xC7, 0xFD, 0x77, 0x92, 0xAC, 0x03, 0x7A,
            ],
            // Order 8 (point B)
            [
                0x26, 0xE8, 0x95, 0x8F, 0xC2, 0xB2, 0x27, 0xB0,
                0x45, 0xC3, 0xF4, 0x89, 0xF2, 0xEF, 0x98, 0xF0,
                0xD5, 0xDF, 0xAC, 0x05, 0xD3, 0xC6, 0x33, 0x39,
                0xB1, 0x38, 0x02, 0x88, 0x6D, 0x53, 0xFC, 0x05,
            ],
        ]
        return smallOrderYCoordinates.contains(yBytes)
    }

    private static func isValidSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.allSatisfy { char in
            (char >= "0" && char <= "9") || (char >= "a" && char <= "f")
        }
    }
}

/// Why an update check could not determine update status (fail-closed).
public enum UpdateCheckFailureReason: Equatable, Sendable {
    case unconfiguredPublicKey
    case invalidCurrentVersion
    case endpointNotAllowed
    case networkError
    case httpError(Int)
    case invalidManifest
    case invalidSignature
}

/// Typed result of a user-triggered update check (ADR-027).
public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(currentVersion: String, currentBuild: Int)
    case updateAvailable(
        version: String,
        build: Int,
        sha256: String,
        releaseNotesURL: URL,
        dmgURL: URL
    )
    case unavailable(UpdateCheckFailureReason)
}
