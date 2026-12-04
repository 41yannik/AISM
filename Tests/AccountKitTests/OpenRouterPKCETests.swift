import XCTest
import AccountKit

/// The pure values of the OpenRouter PKCE flow (ADR-021 amended decision 4).
final class OpenRouterPKCETests: XCTestCase {

    // RFC 7636 Appendix B, copied from https://www.rfc-editor.org/rfc/rfc7636.txt
    // on 2026-10-20.
    private let rfcOctets: [UInt8] = [
        116, 24, 223, 180, 151, 153, 224, 37, 79, 250, 96, 125, 216, 173,
        187, 186, 22, 212, 37, 77, 105, 214, 191, 240, 91, 88, 5, 88, 83,
        132, 141, 121,
    ]
    private let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    private let rfcChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

    // MARK: Verifier, challenge, state

    func testTheRFC7636S256Vector() {
        XCTAssertEqual(OpenRouterPKCE.verifier(from: rfcOctets), rfcVerifier)
        XCTAssertEqual(OpenRouterPKCE.challenge(for: rfcVerifier), rfcChallenge)
    }

    func testAFlowDrawsThirtyTwoVerifierBytesAndSixteenStateBytes() {
        var requested: [Int] = []
        let flow = OpenRouterPKCE.Flow { count in
            requested.append(count)
            return count == 32 ? self.rfcOctets : Array(repeating: 0xFF, count: count)
        }
        XCTAssertEqual(requested, [32, 16])
        XCTAssertEqual(flow.verifier, rfcVerifier)
        XCTAssertEqual(flow.verifier.count, 43)
        XCTAssertEqual(flow.challenge, rfcChallenge)
        XCTAssertEqual(flow.state, "_____________________w")
    }

    func testTheLiveFlowHasDistinctValuesOfTheRightLength() {
        let one = OpenRouterPKCE.Flow()
        let two = OpenRouterPKCE.Flow()
        XCTAssertEqual(one.verifier.count, 43)
        XCTAssertEqual(one.state.count, 22)
        XCTAssertNotEqual(one.verifier, two.verifier)
        XCTAssertNotEqual(one.state, two.state)
        for value in [one.verifier, one.challenge, one.state] {
            XCTAssertNil(value.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")), value)
        }
    }

    // MARK: Authorization URL

    func testTheAuthorizationURLKeepsTheBaseAndCarriesExactlyFiveItems() throws {
        let url = try XCTUnwrap(
            OpenRouterPKCE.authorizationURL(
                base: "https://openrouter.ai/auth", port: 53_682,
                challenge: rfcChallenge, state: "s-1"))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "openrouter.ai")
        XCTAssertEqual(parts.path, "/auth")
        XCTAssertNil(parts.port)
        XCTAssertNil(parts.fragment)
        let items = try XCTUnwrap(parts.queryItems)
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value) }),
            [
                "callback_url": "http://127.0.0.1:53682/callback",
                "code_challenge": rfcChallenge,
                "code_challenge_method": "S256",
                "state": "s-1",
                "key_label": "AI Session Monitor",
            ])
    }

    func testTheAuthorizationURLRefusesABaseWithoutSchemeOrHost() {
        for base in ["", "openrouter.ai/auth", "/auth", "https://"] {
            XCTAssertNil(
                OpenRouterPKCE.authorizationURL(base: base, port: 1, challenge: "c", state: "s"),
                base)
        }
    }

    // MARK: Callback

    func testAMatchingCallbackYieldsTheCode() {
        XCTAssertEqual(
            OpenRouterPKCE.callbackCode(target: "/callback?code=abc-123&state=s-1", expectedState: "s-1"),
            "abc-123")
        XCTAssertEqual(
            OpenRouterPKCE.callbackCode(target: "/callback?state=s-1&code=abc", expectedState: "s-1"),
            "abc")
    }

    func testTheCallbackParserRejectsEverythingElse() {
        let rejected = [
            "/other?code=abc&state=s-1",
            "/callback/x?code=abc&state=s-1",
            "/Callback?code=abc&state=s-1",
            "/?code=abc&state=s-1",
            "/callback?code=abc",
            "/callback?code=abc&state=",
            "/callback?code=abc&state=s-2",
            "/callback?code=abc&state=s-1x",
            "/callback?code=abc&state=S-1",
            "/callback?state=s-1",
            "/callback?code=&state=s-1",
            "/callback?code=abc&code=def&state=s-1",
            "/callback?code=abc&state=s-1&state=s-1",
            "http://127.0.0.1:1/callback?code=abc&state=s-1",
            "callback?code=abc&state=s-1",
            "",
        ]
        for target in rejected {
            XCTAssertNil(OpenRouterPKCE.callbackCode(target: target, expectedState: "s-1"), target)
        }
        XCTAssertNil(OpenRouterPKCE.callbackCode(target: "/callback?code=abc&state=", expectedState: ""))
    }

    func testTheStateComparisonIsExact() {
        XCTAssertTrue(OpenRouterPKCE.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(OpenRouterPKCE.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(OpenRouterPKCE.constantTimeEquals("abc", "abcd"))
        XCTAssertFalse(OpenRouterPKCE.constantTimeEquals("", "a"))
    }

    // MARK: Exchange

    func testTheExchangeBodyCarriesExactlyCodeVerifierAndMethod() throws {
        let body = OpenRouterPKCE.exchangeBody(code: "abc", verifier: rfcVerifier)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(
            object,
            ["code": "abc", "code_verifier": rfcVerifier, "code_challenge_method": "S256"])
    }

    func testTheAnswerParserKeepsOnlyTheKey() {
        XCTAssertEqual(
            OpenRouterPKCE.exchangedKey(from: Data(#"{"key":"sk-or-v1-x","user_id":"u-1"}"#.utf8)),
            "sk-or-v1-x")
        let other = [
            #"{"user_id":"u-1"}"#, #"{"key":""}"#, #"{"key":42}"#, #"{"key":null}"#,
            #"["sk-or-v1-x"]"#, #""sk-or-v1-x""#, #"{"data":{"key":"sk-or-v1-x"}}"#, "",
            "not json",
        ]
        for text in other {
            XCTAssertNil(OpenRouterPKCE.exchangedKey(from: Data(text.utf8)), text)
        }
    }
}
