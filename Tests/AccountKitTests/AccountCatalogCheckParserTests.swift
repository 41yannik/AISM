import XCTest
import DomainCore
@testable import AccountKit

/// Catalog-wide sign-in invariants of ADR-021 §1 and core rule 1: every
/// check the catalog declares is wired to a status parser that fails closed.
/// The Keychain item naming per account is pinned against the real
/// `AccountsModel.keyItem` in `AccountsModelTests`; the real Keychain API is
/// exercised confined to its own file by `DisposableKeychainTests`.
final class AccountCatalogCheckParserTests: XCTestCase {
    /// Every sign-in check the catalog declares is wired to a parser that
    /// fails closed: an answer no documented command produces is neither
    /// signed in nor a found credential (core rule 1). A future check case
    /// must be classified here before it can ship, because the switches
    /// below are exhaustive.
    func testEveryDeclaredCheckFailsClosedOnAnUnreadableAnswer() {
        for account in UsageAccountCatalog.all {
            guard let check = account.signInCapability.check else { continue }
            switch check {
            case .claudeAuthStatus:
                assertFailsClosed(account: account.id) { code, out, _ in
                    AccountCLIStatusParser.claude(exitCode: code, stdout: out)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.claude(
                        exitCode: 0, stdout: #"{"loggedIn":true}"#))
            case .codexLoginStatus:
                assertFailsClosed(account: account.id) {
                    AccountCLIStatusParser.codex(exitCode: $0, stdout: $1, stderr: $2)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.codex(
                        exitCode: 0, stdout: "", stderr: "Logged in using ChatGPT"))
            case .mimoWhoami:
                assertFailsClosed(account: account.id) {
                    AccountCLIStatusParser.mimo(exitCode: $0, stdout: $1, stderr: $2)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.mimo(
                        exitCode: 0, stdout: "●  Provider: MiMo"))
            case .cursorAgentStatus:
                assertFailsClosed(account: account.id) {
                    AccountCLIStatusParser.cursorAgent(exitCode: $0, stdout: $1, stderr: $2)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.cursorAgent(
                        exitCode: 0, stdout: "Logged in as dev@example.com"))
            case .antigravityModels:
                assertFailsClosed(account: account.id) {
                    AccountCLIStatusParser.antigravity(exitCode: $0, stdout: $1, stderr: $2)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.antigravity(exitCode: 0, stdout: "some-model\tSome Model\n"))
                for output in ["Please sign in\tnow\n", "\ta\n", "a\t \n", "a\tA\nnotice\n", "a b\tA\n"] {
                    XCTAssertEqual(
                        AccountCLIStatusParser.antigravity(exitCode: 0, stdout: output), .checkFailed, output)
                }
                XCTAssertEqual(
                    AccountCLIStatusParser.antigravity(
                        exitCode: 0, stdout: "a\tA\n", stderr: "Please sign in"), .checkFailed)
                XCTAssertEqual(
                    AccountCLIStatusParser.antigravity(
                        exitCode: 1, stdout: "", stderr: "Error: Please sign in to view"), .signedOut)
            case .openCodeAuthList:
                assertFailsClosed(account: account.id) {
                    AccountCLIStatusParser.openCodeAuthList(exitCode: $0, stdout: $1, stderr: $2)
                }
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.openCodeAuthList(
                        exitCode: 0, stdout: "● Anthropic oauth\n"))
                // D-10: ANSI color codes and @clack/prompts box gutters parse cleanly.
                assertSignedInAnswerSurvives(
                    account: account.id,
                    state: AccountCLIStatusParser.openCodeAuthList(
                        exitCode: 0,
                        stdout: "\u{001B}[90m│\u{001B}[0m  \u{001B}[32m●\u{001B}[0m  Anthropic oauth\n"))
                XCTAssertEqual(
                    AccountCLIStatusParser.openCodeAuthList(
                        exitCode: 0,
                        stdout: "\u{001B}[2m0 credentials\u{001B}[0m\n"),
                    .signedOut)
                // Prose mentioning "api" or "oauth" must never false-positive as signed in.
                XCTAssertEqual(
                    AccountCLIStatusParser.openCodeAuthList(
                        exitCode: 0,
                        stdout: "Set an API key with opencode auth login\n"),
                    .checkFailed)
                XCTAssertEqual(
                    AccountCLIStatusParser.openCodeAuthList(
                        exitCode: 0,
                        stdout: "Environment OAuth variables are optional\n"),
                    .checkFailed)
            case .credentialFilePresent(let path):
                // Presence only, resolved below the provider home and never
                // read; the path must name a real relative location.
                XCTAssertFalse(path.isEmpty, account.id)
                XCTAssertFalse(path.hasPrefix("/"), "\(account.id): \(path) is absolute")
                XCTAssertFalse(path.contains(".."), "\(account.id): \(path) escapes the provider home")
            case .storedAPIKey, .storedAPIKeyThenLegacyCredentialFile:
                XCTFail("\(account.id): the stored key is the key method's business, not a declared sign-in check")
            }
        }
    }

    /// Garbage through each declared status parser: no exit code and no
    /// wording a documented command does not produce may read as a
    /// sign-in, a found credential or a stored key.
    private func assertFailsClosed(
        account: String,
        parse: (Int32, String, String) -> AccountSignInState,
        line: UInt = #line
    ) {
        let unreadableAnswers = ["", "crash", "usage: unknown flag", "Signed in as someone@example.com"]
        for exitCode: Int32 in [0, 1, 2, 3] {
            for output in unreadableAnswers {
                let state = parse(exitCode, output, output)
                XCTAssertFalse(
                    state.isConnected,
                    "\(account): unreadable answer claimed a sign-in (\(exitCode), \(output))")
                XCTAssertNotEqual(state, .credentialFound, account)
                XCTAssertNotEqual(state, .keyStored, account)
            }
        }
    }

    /// The fail-closed loop must not reward a parser that always fails: the
    /// documented signed-in answer of each command still connects.
    private func assertSignedInAnswerSurvives(
        account: String, state: AccountSignInState, line: UInt = #line
    ) {
        guard case .signedIn = state else {
            XCTFail(
                "\(account): the documented signed-in answer no longer connects (\(state))",
                line: line)
            return
        }
    }
}
