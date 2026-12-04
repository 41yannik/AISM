import XCTest
import HookContract
@testable import RelayKit

final class HostLocatorResolverTests: XCTestCase {

    // MARK: Classification, never the variable

    func testStoresAClassificationNotTheVariable() {
        let locator = HostLocatorResolver.resolve(
            environment: ["TERM_PROGRAM": "vscode"])

        XCTAssertEqual(locator.program, "vsCodeFamily")
        XCTAssertTrue(HostLocatorContract.isKnownProgram(locator.program ?? ""))
    }

    func testEveryKnownTermProgramMapsToTheVocabulary() {
        let cases = [
            "Apple_Terminal": "appleTerminal",
            "iTerm.app": "iterm",
            "vscode": "vsCodeFamily",
            "WezTerm": "wezterm",
            "ghostty": "ghostty",
            "WarpTerminal": "warp",
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(
                HostLocatorResolver.resolve(environment: ["TERM_PROGRAM": raw]).program,
                expected, raw)
        }
    }

    func testAnUnknownHostYieldsNothingRatherThanFreeText() {
        let locator = HostLocatorResolver.resolve(
            environment: ["TERM_PROGRAM": "SomeBrandNewTerminal"])

        XCTAssertNil(locator.program)
        XCTAssertNil(locator.windowToken)
    }

    func testNativeVSCodeExtensionIsClassifiedByItsHostPID() {
        let locator = HostLocatorResolver.resolve(
            environment: ["VSCODE_PID": "28426"])

        XCTAssertEqual(locator.program, "vsCodeFamily")
        XCTAssertNil(
            locator.windowToken,
            "an application PID is not a per-window identifier")
    }

    func testMalformedVSCodePIDDoesNotClassifyAHost() {
        for value in ["", "0", "-1", "abc", "12;open", "99999999999"] {
            XCTAssertNil(
                HostLocatorResolver.resolve(
                    environment: ["VSCODE_PID": value]).program, value)
        }
    }

    // MARK: The privacy rule

    /// `VSCODE_IPC_HOOK_CLI` is a live IPC socket path. It is a handle, so it
    /// may never travel; only its digest does.
    func testIPCHandleIsHashedAndNeverStoredRaw() throws {
        let handle = "/var/folders/t0/T/vscode-ipc-9f3a-secret.sock"
        let locator = HostLocatorResolver.resolve(
            environment: ["VSCODE_IPC_HOOK_CLI": handle])

        let token = try XCTUnwrap(locator.windowToken)
        XCTAssertFalse(token.contains("/"), "no path component may survive")
        XCTAssertFalse(token.contains("secret"))
        XCTAssertFalse(token.contains("vscode-ipc"))
        XCTAssertTrue(token.hasPrefix("vsCodeFamily:"))
        XCTAssertTrue(HostLocatorContract.isWellFormedWindowToken(token))
    }

    /// `TMUX` contains a server socket path plus a session tuple. Same rule.
    func testTmuxServerSocketIsHashed() throws {
        let token = try XCTUnwrap(
            HostLocatorResolver.resolve(
                environment: ["TMUX": "/private/tmp/tmux-501/default,12345,0"]).windowToken)

        XCTAssertFalse(token.contains("/"))
        XCTAssertFalse(token.contains("501"))
    }

    /// Same window means same token, which is the entire point: without that
    /// the locator could not tell two windows apart.
    func testTheSameHandleAlwaysYieldsTheSameToken() {
        let environment = ["VSCODE_IPC_HOOK_CLI": "/tmp/a.sock"]

        XCTAssertEqual(
            HostLocatorResolver.resolve(environment: environment).windowToken,
            HostLocatorResolver.resolve(environment: environment).windowToken)
    }

    func testDifferentWindowsYieldDifferentTokens() {
        let first = HostLocatorResolver.resolve(
            environment: ["VSCODE_IPC_HOOK_CLI": "/tmp/a.sock"]).windowToken
        let second = HostLocatorResolver.resolve(
            environment: ["VSCODE_IPC_HOOK_CLI": "/tmp/b.sock"]).windowToken

        XCTAssertNotEqual(first, second)
    }

    // MARK: Pane identifiers

    /// A pane id must stay readable, because a host CLI needs it verbatim. The
    /// pattern is what makes that safe.
    func testPaneIdentifiersStayReadableInAStrictForm() {
        XCTAssertEqual(
            HostLocatorResolver.resolve(environment: ["WEZTERM_PANE": "7"]).windowToken,
            "wezterm:7")
        XCTAssertEqual(
            HostLocatorResolver.resolve(environment: ["TMUX_PANE": "%12"]).windowToken,
            "tmux:12")
    }

    func testAnythingThatIsNotAPaneIDIsRefusedNotTruncated() {
        for value in [
            "/etc/passwd", "7; rm -rf /", "abc", "", "12345678901",
            "%\u{0}7", "7\n8",
        ] {
            let locator = HostLocatorResolver.resolve(environment: ["WEZTERM_PANE": value])
            XCTAssertNil(locator.windowToken, "accepted: \(value)")
        }
    }

    /// A pane id beats a hashed handle: a host CLI can act on it directly.
    func testPaneIdentifierWinsOverAHashedHandle() {
        let locator = HostLocatorResolver.resolve(environment: [
            "TMUX_PANE": "3",
            "VSCODE_IPC_HOOK_CLI": "/tmp/a.sock",
        ])

        XCTAssertEqual(locator.windowToken, "tmux:3")
    }

    // MARK: Shape contract

    func testEveryProducedTokenPassesTheWireValidator() {
        let environments: [[String: String]] = [
            ["VSCODE_IPC_HOOK_CLI": "/tmp/a.sock"],
            ["ITERM_SESSION_ID": "w0t1p0:8F3A-4C21"],
            ["TERM_SESSION_ID": "ABCDEF-1234"],
            ["TMUX": "/tmp/tmux-501/default,1,0"],
            ["WEZTERM_PANE": "9"],
            ["KITTY_WINDOW_ID": "4"],
        ]
        for environment in environments {
            guard
                let token =
                    HostLocatorResolver
                    .resolve(environment: environment).windowToken
            else {
                return XCTFail("no token for \(environment.keys)")
            }
            XCTAssertTrue(HostLocatorContract.isWellFormedWindowToken(token), token)
            XCTAssertLessThanOrEqual(
                token.utf8.count, HostLocatorContract.maximumComponentBytes)
        }
    }

    func testAnEmptyEnvironmentProducesAnEmptyLocator() {
        XCTAssertTrue(HostLocatorResolver.resolve(environment: [:]).isEmpty)
    }

    func testAnOversizedHandleIsIgnoredRatherThanHashed() {
        let huge = String(repeating: "x", count: 5_000)

        XCTAssertNil(
            HostLocatorResolver.resolve(
                environment: ["VSCODE_IPC_HOOK_CLI": huge]).windowToken)
    }
}
