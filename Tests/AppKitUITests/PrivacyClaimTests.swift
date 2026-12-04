import XCTest
import AccountKit
import UpdateCheckKit
@testable import AppKitUI

/// The privacy texts must stay true to the code. Until 2026-10-01 the Info
/// tab said "kein Konto" and, in warning orange, "Es werden keine
/// Modellkonten … abgefragt", while ADR-021 balance requests to DeepSeek,
/// Moonshot and OpenRouter had shipped. Same pattern as RF-06 in
/// `ReadinessDocumentationEvidenceTests`: the claim is checked against the
/// implementation, not against itself.
final class PrivacyClaimTests: XCTestCase {

    /// Display names for every host the balance client may call.
    private let providerNameByHost = [
        "openrouter.ai": "OpenRouter",
        "api.deepseek.com": "DeepSeek",
        "api.moonshot.ai": "Kimi",
        "api.anthropic.com": "Anthropic",
        "api.openai.com": "OpenAI",
        "management-api.x.ai": "xAI",
        "api.cursor.com": "Cursor",
        "opencode.ai": "OpenCode",
    ]

    private var shownTexts: [String] {
        get throws {
            [
                L10n.text("settings.info.summary", default: ""),
                L10n.text("settings.info.providerPending", default: ""),
                String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters),
            ]
        }
    }

    func testNoTextDeniesTheDocumentedAccountRequests() throws {
        XCTAssertFalse(
            AccountBalanceEndpoint.allowedHosts.isEmpty,
            "update this test when the balance requests are removed")
        for text in try shownTexts {
            let lowered = text.lowercased()
            XCTAssertFalse(lowered.contains("keine modellkonten"), text)
            XCTAssertFalse(lowered.contains("kein konto und"), text)
            XCTAssertFalse(lowered.contains("kein nutzerkonto"), text)
        }
    }

    func testTheNetworkSentenceNamesEveryProviderThatIsAsked() throws {
        let network = L10n.text("settings.info.providerPending", default: "")
        let details = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
        for host in AccountBalanceEndpoint.allowedHosts {
            let name = try XCTUnwrap(providerNameByHost[host], "name the new host \(host) here")
            XCTAssertTrue(network.contains(name), "Info tab omits \(name)")
            XCTAssertTrue(details.contains(name), "privacy details omit \(name)")
        }
    }

    /// The OpenRouter PKCE key exchange (ADR-021 amended decision 4) is an
    /// outgoing request next to the balance fetches. Until 2026-11-03 both
    /// texts called the balance fetch the only connection.
    func testTheNetworkTextsNameTheOpenRouterSignInExchange() throws {
        XCTAssertEqual(
            AccountBalanceEndpoint.openRouterKeyExchange?.absoluteString,
            "https://openrouter.ai/api/v1/auth/keys",
            "update this test when the sign-in exchange is removed")
        let network = L10n.text("settings.info.providerPending", default: "")
        let details = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
        for text in [network, details] {
            XCTAssertFalse(text.contains("Einzige Netzwerkverbindung"), text)
            XCTAssertTrue(text.contains("Anmeldung bei OpenRouter"), text)
        }
    }

    /// The privacy details list what the exchange sends: the code, a one-time
    /// check value and the name of the check method. A fourth field would make
    /// that sentence false.
    func testTheExchangeSendsOnlyTheFieldsThePrivacyTextNames() throws {
        let body = OpenRouterPKCE.exchangeBody(code: "c", verifier: "v")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["code", "code_verifier", "code_challenge_method"])
        let details = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
        XCTAssertTrue(details.contains("nur dieser Code, ein einmaliger Prüfwert und der Name des Prüfverfahrens"))
    }

    /// The Claude Code and Codex limit queries and the provider sign-ins reach
    /// the internet through the provider's own program or the browser. A text
    /// that says "only in these cases" has to name them, or it denies them.
    func testTheNetworkTextsNameWhatProviderProgramsSend() throws {
        let network = L10n.text("settings.info.providerPending", default: "")
        let details = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
        for text in [network, details] {
            XCTAssertTrue(text.contains("Claude Code"), text)
            XCTAssertTrue(text.contains("Codex"), text)
            XCTAssertTrue(text.contains("Browser"), text)
            XCTAssertTrue(text.contains("Programm des Anbieters") || text.contains("Anmeldeprogramm"), text)
        }
    }

    /// The user-triggered update check (ADR-027) connects to its single fixed
    /// host; both privacy texts must name it honestly.
    func testTheNetworkTextsNameTheUpdateCheckHost() throws {
        let network = L10n.text("settings.info.providerPending", default: "")
        let details = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
        for text in [network, details] {
            XCTAssertTrue(
                text.contains(UpdateCheckEndpoint.allowedHost),
                "privacy text omits update host \(UpdateCheckEndpoint.allowedHost)")
        }
    }
}
