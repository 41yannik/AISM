#!/usr/bin/env swift
// Offline Ed25519 release manifest helper for AISessionMonitor (ADR-027).
// Never commit private keys to the repository.
//
// Usage:
//   scripts/sign-update-manifest.swift --generate-keypair
//   scripts/sign-update-manifest.swift --sign \
//     --private-key-env AISM_UPDATE_PRIVATE_KEY \
//     --version 0.1.0 --build 2 \
//     --sha256 <64-hex-chars> \
//     --release-notes-url https://aisessionmonitor.yannik-h-huber.de/releases/0.1.0 \
//     --dmg-url https://aisessionmonitor.yannik-h-huber.de/downloads/AISessionMonitor-0.1.0.dmg \
//     --output /tmp/latest.json
//   scripts/sign-update-manifest.swift --verify \
//     --manifest /tmp/latest.json \
//     --public-key <base64-32-byte-public-key>

import CryptoKit
import Foundation

struct UpdateManifestPayload: Codable {
    var scheme: Int = 1
    var product: String = "de.yannik.AISessionMonitor"
    var version: String
    var build: Int
    var sha256: String
    var releaseNotesURL: String
    var dmgURL: String
}

struct SignedUpdateManifest: Codable {
    var payload: UpdateManifestPayload
    var signature: String
}

let allowedHost = "aisessionmonitor.yannik-h-huber.de"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func canonicalData(for payload: UpdateManifestPayload) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(payload)
}

func isValidAllowedURL(_ raw: String) -> Bool {
    guard let url = URL(string: raw),
        url.scheme?.lowercased() == "https",
        url.host?.lowercased() == allowedHost,
        url.port == nil,
        url.user == nil,
        url.password == nil
    else { return false }
    return true
}

func isValidSHA256(_ value: String) -> Bool {
    guard value.count == 64 else { return false }
    return value.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
}

func isValidSemver(_ value: String) -> Bool {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return false }
    return parts.allSatisfy { part in
        !part.isEmpty && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber)
            && Int(part) != nil
    }
}

func flagValue(_ name: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: name), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let args = Array(CommandLine.arguments.dropFirst())

if args.contains("--generate-keypair") {
    let privateKey = Curve25519.Signing.PrivateKey()
    let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    let privateKeyBase64 = privateKey.rawRepresentation.base64EncodedString()
    print("PUBLIC_KEY_BASE64=\(publicKeyBase64)")
    print("PRIVATE_KEY_BASE64=\(privateKeyBase64)")
    FileHandle.standardError.write(
        Data(
            "Store PRIVATE_KEY_BASE64 offline (Keychain or password manager). Never commit it.\n"
                .utf8))
    exit(0)
}

if args.contains("--sign") {
    let keyBase64: String
    if let envName = flagValue("--private-key-env", in: args) {
        guard let value = ProcessInfo.processInfo.environment[envName], !value.isEmpty else {
            fail("environment variable \(envName) is not set or empty")
        }
        keyBase64 = value
    } else if let keyFile = flagValue("--private-key-file", in: args) {
        guard let text = try? String(contentsOfFile: keyFile, encoding: .utf8) else {
            fail("cannot read private key file \(keyFile)")
        }
        keyBase64 = text
    } else {
        fail("provide --private-key-env <ENV_VAR> or --private-key-file <PATH>")
    }

    guard let rawKey = Data(base64Encoded: keyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
        let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey)
    else {
        fail("invalid Ed25519 private key (expected base64-encoded 32-byte raw key)")
    }

    guard let version = flagValue("--version", in: args), isValidSemver(version),
        let buildRaw = flagValue("--build", in: args), let build = Int(buildRaw), build > 0,
        let sha256 = flagValue("--sha256", in: args)?.lowercased(), isValidSHA256(sha256),
        let releaseNotesURL = flagValue("--release-notes-url", in: args),
        isValidAllowedURL(releaseNotesURL),
        let dmgURL = flagValue("--dmg-url", in: args),
        isValidAllowedURL(dmgURL),
        let outputPath = flagValue("--output", in: args)
    else {
        fail(
            "missing or invalid arguments (--version major.minor.patch, --build, --sha256, --release-notes-url, --dmg-url, --output; URLs must use https://\(allowedHost))"
        )
    }

    let payload = UpdateManifestPayload(
        version: version,
        build: build,
        sha256: sha256,
        releaseNotesURL: releaseNotesURL,
        dmgURL: dmgURL)
    do {
        let canonical = try canonicalData(for: payload)
        let signature = try privateKey.signature(for: canonical)
        guard privateKey.publicKey.isValidSignature(signature, for: canonical) else {
            fail("self-verification failed")
        }
        let manifest = SignedUpdateManifest(
            payload: payload,
            signature: signature.base64EncodedString())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var encoded = try encoder.encode(manifest)
        encoded.append(0x0A)
        try encoded.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        print("Signed manifest written to \(outputPath)")
        exit(0)
    } catch {
        fail("signing failed: \(error)")
    }
}

if args.contains("--verify") {
    guard let manifestPath = flagValue("--manifest", in: args),
        let publicKeyBase64 = flagValue("--public-key", in: args),
        let rawPublicKey = Data(
            base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
        let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawPublicKey)
    else {
        fail("provide --manifest <PATH> and --public-key <BASE64>")
    }
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
        let signed = try JSONDecoder().decode(SignedUpdateManifest.self, from: data)
        guard let sig = Data(base64Encoded: signed.signature), sig.count == 64 else {
            fail("invalid signature encoding")
        }
        let canonical = try canonicalData(for: signed.payload)
        guard publicKey.isValidSignature(sig, for: canonical) else {
            fail("signature verification failed")
        }
        guard signed.payload.scheme == 1,
            signed.payload.product == "de.yannik.AISessionMonitor",
            isValidSemver(signed.payload.version),
            signed.payload.build > 0,
            isValidSHA256(signed.payload.sha256),
            isValidAllowedURL(signed.payload.releaseNotesURL),
            isValidAllowedURL(signed.payload.dmgURL)
        else {
            fail("manifest payload validation failed")
        }
        print("Verified manifest for version \(signed.payload.version) (build \(signed.payload.build))")
        exit(0)
    } catch {
        fail("verification failed: \(error)")
    }
}

fail("usage: sign-update-manifest.swift [--generate-keypair | --sign ... | --verify ...]")
