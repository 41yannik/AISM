import CryptoKit
import Foundation

/// The values of one OpenRouter OAuth PKCE sign-in (ADR-021 amended decision
/// 4), pure and deterministic given the random bytes. This file builds and
/// parses; it never sends or receives anything. Docs: OpenRouter OAuth PKCE
/// guide, https://openrouter.ai/docs/use-cases/oauth-pkce, read 2026-10-20.
public enum OpenRouterPKCE {
    /// The path the browser is sent back to on the loopback listener.
    public static let callbackPath = "/callback"
    public static let challengeMethod = "S256"
    /// The name OpenRouter shows for the key it issues.
    public static let keyLabel = "AI Session Monitor"

    /// One pending flow. Held in memory only, never stored.
    public struct Flow: Equatable, Sendable {
        public let verifier: String
        public let challenge: String
        public let state: String

        /// Draws 32 verifier bytes, then 16 state bytes.
        public init(randomBytes: (Int) -> [UInt8]) {
            verifier = OpenRouterPKCE.verifier(from: randomBytes(32))
            challenge = OpenRouterPKCE.challenge(for: verifier)
            state = OpenRouterPKCE.base64URL(Data(randomBytes(16)))
        }

        /// The system's cryptographically secure generator.
        public init() {
            self.init { count in
                var generator = SystemRandomNumberGenerator()
                return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            }
        }
    }

    /// Base64url of the bytes without padding (RFC 7636 section 4.1).
    public static func verifier(from bytes: [UInt8]) -> String {
        base64URL(Data(bytes))
    }

    /// S256: base64url of the SHA-256 of the verifier's ASCII bytes.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// The loopback address the browser is redirected to. AISM never requests it.
    public static func callbackURL(port: UInt16) -> String {
        "http://127.0.0.1:\(port)\(callbackPath)"
    }

    /// `base` with exactly the five PKCE query items appended. The base
    /// literal lives with the browser opener, where the boundary test sees it.
    public static func authorizationURL(
        base: String, port: UInt16, challenge: String, state: String
    ) -> URL? {
        guard var parts = URLComponents(string: base), parts.scheme != nil,
            let host = parts.host, !host.isEmpty
        else { return nil }
        parts.queryItems =
            (parts.queryItems ?? []) + [
                URLQueryItem(name: "callback_url", value: callbackURL(port: port)),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: challengeMethod),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "key_label", value: keyLabel),
            ]
        return parts.url
    }

    /// The code from a callback request target (`/callback?code=…&state=…`),
    /// or nil unless the path is exactly the callback path, `state` occurs
    /// once and equals `expectedState`, and `code` occurs once and is not empty.
    public static func callbackCode(target: String, expectedState: String) -> String? {
        guard target.hasPrefix("/"), let parts = URLComponents(string: target),
            parts.scheme == nil, parts.host == nil, parts.path == callbackPath,
            let items = parts.queryItems
        else { return nil }
        let states = items.filter { $0.name == "state" }
        let codes = items.filter { $0.name == "code" }
        guard states.count == 1, codes.count == 1,
            let state = states[0].value, !state.isEmpty,
            let code = codes[0].value, !code.isEmpty,
            constantTimeEquals(state, expectedState)
        else { return nil }
        return code
    }

    /// Compares without stopping at the first differing byte.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }

    /// The JSON body of the key exchange.
    public static func exchangeBody(code: String, verifier: String) -> Data {
        let body = ["code": code, "code_verifier": verifier, "code_challenge_method": challengeMethod]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// Only the issued key from the exchange answer; the rest of the body is dropped.
    public static func exchangedKey(from body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let key = object["key"] as? String, !key.isEmpty
        else { return nil }
        return key
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
