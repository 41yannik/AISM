import XCTest
@testable import AccountKit
import DomainCore

final class AccountCLIStatusTests: XCTestCase {
    func testClaudeStatusKeepsOnlyTheMappedPlan() {
        let json = #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","orgName":"X","subscriptionType":"max"}"#
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 0, stdout: json), .signedIn(plan: "Max"))
        let unknownPlan = #"{"loggedIn":true,"subscriptionType":"something-new"}"#
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 0, stdout: unknownPlan), .signedIn(plan: nil))
    }

    func testClaudeSignedOutAndGarbage() {
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 1, stdout: #"{"loggedIn":false}"#), .signedOut)
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 1, stdout: "Not logged in"), .signedOut)
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 2, stdout: "crash"), .checkFailed)
        // A JSON claim contradicting the exit code is not a login.
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 1, stdout: #"{"loggedIn":true}"#), .checkFailed)
        XCTAssertEqual(AccountCLIStatusParser.claude(exitCode: 1, stdout: ""), .checkFailed)
    }

    /// ADR-020 amendment 2026-10-09: `authMethod` becomes a fixed enum;
    /// `configDirectory`, e-mail and organization never leave the parser.
    func testClaudeAuthMethodIsAFixedEnumAndNothingElseSurvives() {
        let subscription =
            #"{"loggedIn":true,"authMethod":"claude.ai","configDirectory":"/Users/someone/.claude","email":"a@b.c","orgName":"X","subscriptionType":"pro"}"#
        XCTAssertEqual(
            AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: subscription),
            ClaudeAuthStatus(state: .signedIn(plan: "Pro"), method: .claudeAI))
        let console = #"{"loggedIn":true,"authMethod":"api_key","apiProvider":"firstParty"}"#
        XCTAssertEqual(
            AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: console),
            ClaudeAuthStatus(state: .signedIn(plan: nil), method: .apiKey))
        let helper = #"{"loggedIn":true,"authMethod":"api_key_helper"}"#
        XCTAssertEqual(AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: helper).method, .apiKeyHelper)
        let signedOut = #"{"loggedIn":false,"authMethod":"none"}"#
        XCTAssertEqual(
            AccountCLIStatusParser.claudeStatus(exitCode: 1, stdout: signedOut),
            ClaudeAuthStatus(state: .signedOut, method: .none))
        let novel = #"{"loggedIn":true,"authMethod":"sso_v2_internal_name"}"#
        XCTAssertEqual(AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: novel).method, .unknown)
        XCTAssertEqual(AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: #"{"loggedIn":true}"#).method, .none)
        XCTAssertEqual(
            AccountCLIStatusParser.claudeStatus(exitCode: 2, stdout: "crash"),
            ClaudeAuthStatus(state: .checkFailed, method: .none))
        // The whole answer is two fixed values: no string from the JSON
        // is reachable from the result.
        let mirror = Mirror(reflecting: AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: subscription))
        XCTAssertEqual(mirror.children.map { $0.label ?? "" }, ["state", "method"])
        XCTAssertFalse(
            String(describing: AccountCLIStatusParser.claudeStatus(exitCode: 0, stdout: subscription))
                .contains("someone"))
    }

    func testCodexStatusLines() {
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 0, stdout: "Logged in using ChatGPT\n"),
            .signedIn(plan: "ChatGPT"))
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 0, stdout: "Logged in using an API key - sk-***"),
            .signedIn(plan: "API-Schlüssel"))
        XCTAssertEqual(AccountCLIStatusParser.codex(exitCode: 1, stdout: "Not logged in"), .signedOut)
        XCTAssertEqual(AccountCLIStatusParser.codex(exitCode: 0, stdout: ""), .checkFailed)
    }

    /// Plan F3 (S-04): a non-zero exit is a failed check unless Codex says
    /// "not logged in"; that wording means signed out whatever the exit.
    func testAFailingCodexStatusCommandIsAFailedCheck() {
        XCTAssertEqual(
            AccountCLIStatusParser.codex(
                exitCode: 2, stdout: "", stderr: "error: failed to read config"),
            .checkFailed)
        XCTAssertEqual(AccountCLIStatusParser.codex(exitCode: 1, stdout: ""), .checkFailed)
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 0, stdout: "Not logged in"), .signedOut)
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 3, stdout: "", stderr: "Not logged in\n"),
            .signedOut)
    }

    /// codex-cli 0.159.2 answers on stderr with an empty stdout (verified on
    /// the reference machine, 2026-10-01). Reading stdout only kept every
    /// signed-in Codex at "Wird geprüft …".
    func testCodexAnswerOnStderrIsRead() {
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 0, stdout: "", stderr: "Logged in using ChatGPT\n"),
            .signedIn(plan: "ChatGPT"))
        XCTAssertEqual(
            AccountCLIStatusParser.codex(exitCode: 1, stdout: "", stderr: "Not logged in\n"),
            .signedOut)
    }

    /// Shapes from the mimo 0.1.15 `whoami` handler (clack log output, ANSI
    /// when a TTY). The user id is made up and must not survive parsing.
    func testMimoWhoamiKeepsOnlyTheSignedInFlag() {
        let uid = "8217364519"
        let signedIn = "┌  Current user\n│\n●  Provider: MiMo\n│\n●  User ID: \(uid)\n└\n"
        let result = AccountCLIStatusParser.mimo(exitCode: 0, stdout: signedIn)
        XCTAssertEqual(result, .signedIn(plan: nil))
        XCTAssertFalse(String(describing: result).contains(uid))
        let oauth = "\u{1B}[90m│\u{1B}[39m\n\u{1B}[34m●\u{1B}[39m  Provider: MiMo\n●  Type: oauth\n"
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 0, stdout: oauth), .signedIn(plan: nil))
        XCTAssertEqual(
            AccountCLIStatusParser.mimo(exitCode: 0, stdout: "", stderr: signedIn),
            .signedIn(plan: nil))
    }

    func testMimoWhoamiSignedOutAndGarbage() {
        let notLoggedIn = "┌  Current user\n│\n■  Not logged in. Run `mimo auth login` to log in.\n"
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 0, stdout: notLoggedIn), .signedOut)
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 1, stdout: notLoggedIn), .signedOut)
        // A claim with a failing exit, an empty or an unknown answer: no guess.
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 1, stdout: "●  Provider: MiMo"), .checkFailed)
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 0, stdout: ""), .checkFailed)
        XCTAssertEqual(AccountCLIStatusParser.mimo(exitCode: 0, stdout: "●  Provider: OpenAI"), .checkFailed)
    }

    func testOpenCodeAuthListStripsRealANSIEscapeSequences() {
        let esc = "\u{001B}"
        let coloredOAuth =
            "\(esc)[90m│\(esc)[39m  OpenRouter \(esc)[2moauth\(esc)[22m\n"
        XCTAssertEqual(
            AccountCLIStatusParser.openCodeAuthList(exitCode: 0, stdout: coloredOAuth),
            .signedIn(plan: nil))

        let coloredBullet =
            "\(esc)[90m┌\(esc)[39m  Credentials\n\(esc)[90m│\(esc)[39m  \(esc)[34m●\(esc)[39m  Anthropic \(esc)[2mapi\(esc)[22m\n"
        XCTAssertEqual(
            AccountCLIStatusParser.openCodeAuthList(exitCode: 0, stdout: coloredBullet),
            .signedIn(plan: nil))

        let coloredSignedOut =
            "\(esc)[90m│\(esc)[39m  \(esc)[31mNo credentials\(esc)[0m\n"
        XCTAssertEqual(
            AccountCLIStatusParser.openCodeAuthList(exitCode: 0, stdout: coloredSignedOut),
            .signedOut)

        let coloredProse =
            "\(esc)[33mRun opencode auth login for api access\(esc)[0m\n"
        XCTAssertEqual(
            AccountCLIStatusParser.openCodeAuthList(exitCode: 0, stdout: coloredProse),
            .checkFailed)
    }

    func testKeyValidationRejectsWhitespaceInsideAndControlCharacters() {
        XCTAssertEqual(AccountKeyValidation.normalized("  sk-abc \n"), "sk-abc")
        XCTAssertNil(AccountKeyValidation.normalized("sk abc"))
        XCTAssertNil(AccountKeyValidation.normalized("sk-\u{7}"))
        XCTAssertNil(AccountKeyValidation.normalized(""))
        XCTAssertNil(AccountKeyValidation.normalized(String(repeating: "a", count: 513)))
    }

    func testInMemoryStoreRoundTrip() throws {
        let store = InMemorySecretStore()
        try store.setSecret(" key ", for: "openrouter")
        XCTAssertEqual(try store.secret(for: "openrouter"), "key")
        try store.removeSecret(for: "openrouter")
        XCTAssertNil(try store.secret(for: "openrouter"))
        XCTAssertThrowsError(try store.setSecret("a b", for: "openrouter"))
    }
}
