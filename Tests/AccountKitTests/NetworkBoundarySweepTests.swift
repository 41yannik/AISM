import XCTest
import DomainCore
@testable import AccountKit

/// AGENTS.md rule 2 / ADR-021: the only outbound product network path is the
/// documented balance fetch. This sweep fails the build when a networking API
/// or an http(s) URL literal shows up in any Sources file that is not named
/// below with a reason. Allowlisting is per file, never per directory, and
/// URL literals are additionally bound to the hosts listed for that file.
///
/// Full-line comments are ignored: a comment cannot open a connection.
final class NetworkBoundarySweepTests: XCTestCase {

    // MARK: Allowlists

    private struct Allowance {
        /// Networking API tokens this file may use.
        let apis: Set<String>
        /// Hosts its http(s) literals may name.
        let hosts: Set<String>
        let reason: String
    }

    private static let allowances: [String: Allowance] = [
        "AccountKit/AccountBalanceClient.swift": Allowance(
            apis: ["URLSession", "URLRequest"],
            hosts: [
                "openrouter.ai", "api.deepseek.com", "api.moonshot.ai",
                "api.anthropic.com", "api.openai.com", "management-api.x.ai",
                "api.cursor.com", "opencode.ai",
            ],
            reason: "ADR-021: documented balance and organization endpoints, HTTPS, fixed hosts, user-stored key"),
        "UpdateCheckKit/UpdateCheckClient.swift": Allowance(
            apis: ["URLSession", "URLRequest"],
            hosts: ["aisessionmonitor.yannik-h-huber.de"],
            reason: "ADR-027: user-triggered signed update manifest fetch, HTTPS, fixed host, ephemeral session, no identifiers"),
        "OTLPKit/OTLPHTTPReceiver.swift": Allowance(
            apis: ["Network", "NWListener", "NWConnection", "NWParameters", "NWEndpoint"],
            hosts: ["127.0.0.1"],
            reason: "inbound OTLP receiver bound to the loopback address only"),
        "AccountKit/OAuthLoopbackListener.swift": Allowance(
            apis: ["Network", "NWListener", "NWConnection", "NWParameters", "NWEndpoint"],
            hosts: ["127.0.0.1"],
            reason:
                "one-shot OAuth callback listener bound to the loopback address only, open while one sign-in is pending (ADR-021 amended decision 4)"
        ),
        "AccountKit/OpenRouterPKCE.swift": Allowance(
            apis: [],
            hosts: ["127.0.0.1"],
            reason:
                "loopback callback URL named in the OpenRouter PKCE authorization URL; never requested by this file (ADR-021 amended decision 4)"
        ),
        "AppKitUI/OpenRouterSignInOpener.swift": Allowance(
            apis: [],
            hosts: ["openrouter.ai"],
            reason:
                "OpenRouter PKCE authorization page opened in the user's browser; never requested by this file (ADR-021 amended decision 4)"
        ),
        "DomainCore/UsageAccountCatalog.swift": Allowance(
            apis: [],
            hosts: [
                "openrouter.ai", "platform.deepseek.com", "platform.kimi.ai",
                "console.mistral.ai", "docs.z.ai",
            ],
            reason:
                "the PKCE authorization page and the official API-key pages of the browser-first sign-in, opened in the user's browser and never requested (ADR-021 amendment 2026-10-24)"
        ),
        "AISMCLI/main.swift": Allowance(
            apis: [],
            hosts: ["127.0.0.1"],
            reason: "loopback OTLP endpoint written into a provider configuration, never requested"),
        "AppKitUI/SettingsPages.swift": Allowance(
            apis: [],
            hosts: [
                "openrouter.ai", "platform.claude.com", "platform.openai.com", "console.x.ai",
                "cursor.com",
            ],
            reason: "organization admin-key pages opened in the user's browser, never requested by AISM"),
    ]

    /// Tokens that open or accept a network path, matched as substrings.
    private static let networkTokens: [String] = [
        "URLSession", "URLRequest", "NSURLConnection", "NWConnection", "NWListener",
        "NWBrowser", "NWEndpoint", "NWParameters", "CFStream", "CFReadStream", "CFWriteStream",
        "getStreamsToHost", "WKWebView", "WebKit", "CFSocket", "NSNetService",
        "AF_INET", "sockaddr_in", "getaddrinfo", "curl", "wget",
    ]

    /// `import Network` is reported as the token "Network".
    private static let importNetwork = try! NSRegularExpression(pattern: #"^\s*import\s+Network\b"#)
    private static let urlLiteral = try! NSRegularExpression(
        pattern: #"https?://([^/\s"\\:?#\)]+)"#)

    // MARK: Sweep

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    private func swiftFiles() throws -> [(relative: String, lines: [String])] {
        let root = sources.standardizedFileURL
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard
            let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys)
        else {
            XCTFail("cannot enumerate Sources"); return []
        }
        var files: [(String, [String])] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let relative = String(url.standardizedFileURL.path.dropFirst(root.path.count + 1))
            let text = try String(contentsOf: url, encoding: .utf8)
            files.append((relative, text.components(separatedBy: .newlines)))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    /// One violation per offending line, naming file, line and cause.
    static func violations(in files: [(relative: String, lines: [String])]) -> [String] {
        var found: [String] = []
        for file in files {
            let allowance = allowances[file.relative]
            for (index, raw) in file.lines.enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("//") { continue }
                let place = "\(file.relative):\(index + 1)"

                for token in networkTokens where line.contains(token) {
                    if allowance?.apis.contains(token) != true {
                        found.append("\(place): network API \(token) outside the allowlist")
                    }
                }
                let whole = NSRange(line.startIndex..., in: line)
                if importNetwork.firstMatch(in: line, range: whole) != nil,
                    allowance?.apis.contains("Network") != true
                {
                    found.append("\(place): import Network outside the allowlist")
                }
                for match in urlLiteral.matches(in: line, range: whole) {
                    let host = (line as NSString).substring(with: match.range(at: 1)).lowercased()
                    if allowance?.hosts.contains(host) != true {
                        found.append("\(place): URL literal for host \(host) outside the allowlist")
                    }
                }
            }
        }
        return found
    }

    func testNoNetworkPathOutsideTheAllowlist() throws {
        let files = try swiftFiles()
        XCTAssertGreaterThan(files.count, 100, "the sweep must actually see the sources")
        XCTAssertEqual(Self.violations(in: files), [])
    }

    /// An allowance that no longer matches anything is dead weight that would
    /// silently widen the boundary again, so each must still be exercised.
    func testEveryAllowanceStillMatchesItsFile() throws {
        let files = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, $0.lines) })
        for (path, allowance) in Self.allowances {
            let lines = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            let text = lines.joined(separator: "\n")
            for host in allowance.hosts {
                XCTAssertTrue(text.contains(host), "\(path) no longer names \(host)")
            }
            for api in allowance.apis where api != "Network" {
                XCTAssertTrue(text.contains(api), "\(path) no longer uses \(api)")
            }
            XCTAssertFalse(allowance.reason.isEmpty)
        }
    }

    /// The OTLP receiver may only accept on the loopback address.
    func testOTLPReceiverStaysOnLoopback() throws {
        let text = try String(
            contentsOf: sources.appendingPathComponent("OTLPKit/OTLPHTTPReceiver.swift"),
            encoding: .utf8)
        XCTAssertTrue(text.contains("requiredLocalEndpoint"))
        XCTAssertTrue(text.contains("NWEndpoint.Host(\"127.0.0.1\")"))
    }

    /// The OAuth callback listener may only accept on the loopback address.
    func testOAuthCallbackListenerStaysOnLoopback() throws {
        let text = try String(
            contentsOf: sources.appendingPathComponent("AccountKit/OAuthLoopbackListener.swift"),
            encoding: .utf8)
        XCTAssertTrue(text.contains("requiredLocalEndpoint"))
        XCTAssertTrue(text.contains("NWEndpoint.Host(\"127.0.0.1\")"))
    }

    /// Detector self-test on synthetic input: the sweep must really flag.
    func testTheDetectorFlagsSyntheticViolations() {
        let bad: [(relative: String, lines: [String])] = [
            (
                "Foo/Bar.swift",
                [
                    "let s = URLSession.shared",
                    "import Network",
                    "let u = URL(string: \"https://evil.example/x\")",
                    "let w = WKWebView()",
                    "// URLSession in a comment is fine",
                ]
            ),
            ("AppKitUI/AppDelegate.swift", ["let u = \"https://evil.example/x\""]),
            ("AccountKit/AccountBalanceClient.swift", ["let s = NWConnection"]),
        ]
        XCTAssertEqual(Self.violations(in: bad).count, 6)
        XCTAssertEqual(Self.violations(in: [("Foo/Bar.swift", ["// URLSession", "let a = 1"])]), [])
    }

    // MARK: AccountBalanceClient host allowlist (ADR-021)

    /// Exhaustive on purpose: a new quota source stops this file compiling
    /// until it is classified here and given (or denied) an endpoint.
    private func hasNetworkEndpoint(_ source: UsageAccountQuotaSource) -> Bool {
        switch source {
        case .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage: return true
        case .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage, .none: return false
        }
    }

    private static let allSources: [UsageAccountQuotaSource] = [
        .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage,
        .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage, .none,
    ]

    /// Every organization source is a network endpoint by definition
    /// (ADR-021 amendment, P4); the enum is CaseIterable so a new case lands
    /// here and in the host comparison below without a code change.
    private static let organizationSources = UsageAccountOrganizationSource.allCases

    func testHostAllowlistEqualsTheCatalogQuotaSourceHosts() throws {
        XCTAssertEqual(
            AccountBalanceEndpoint.allowedHosts,
            [
                "openrouter.ai", "api.deepseek.com", "api.moonshot.ai",
                "api.anthropic.com", "api.openai.com", "management-api.x.ai",
                "api.cursor.com", "opencode.ai", "opencode.ai",
            ])
        // `opencode.ai` is pinned to the exact Go usage path, never the root site.
        XCTAssertTrue(
            AccountBalanceEndpoint.isAllowed(
                URL(string: "https://opencode.ai/inference/go/v1/usage")!))
        XCTAssertFalse(AccountBalanceEndpoint.isAllowed(URL(string: "https://opencode.ai/")!))
        XCTAssertFalse(
            AccountBalanceEndpoint.isAllowed(
                URL(string: "https://opencode.ai/inference/go/v1/usage?extra=1")!))

        for source in Self.allSources {
            let url = AccountBalanceEndpoint.url(for: source)
            XCTAssertEqual(url != nil, hasNetworkEndpoint(source), "\(source)")
            if let url {
                XCTAssertTrue(AccountBalanceEndpoint.isAllowed(url), "\(source) endpoint must be allowed")
            }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for source in Self.organizationSources {
            let url = AccountBalanceEndpoint.url(for: source, teamID: "team", now: now)
            XCTAssertNotNil(url, "\(source)")
            if let url {
                XCTAssertTrue(AccountBalanceEndpoint.isAllowed(url), "\(source) endpoint must be allowed")
            }
        }

        let catalogSources = Set(UsageAccountCatalog.all.map(\.quotaSource).filter(hasNetworkEndpoint))
        let catalogOrganizationSources = Set(UsageAccountCatalog.all.compactMap(\.organizationSource))
        var catalogHosts = Set(
            catalogSources.compactMap {
                AccountBalanceEndpoint.url(for: $0)?.host?.lowercased()
            })
        catalogHosts.formUnion(
            catalogOrganizationSources.compactMap {
                AccountBalanceEndpoint.url(for: $0, teamID: "team", now: now)?.host?.lowercased()
            })
        XCTAssertEqual(
            catalogHosts, AccountBalanceEndpoint.allowedHosts,
            "every allowed host needs a catalog source, and every catalog endpoint an allowed host")
        for source in Self.allSources where hasNetworkEndpoint(source) {
            XCTAssertTrue(
                catalogSources.contains(source),
                "\(source) has an endpoint but no catalog account uses it")
        }
        for source in Self.organizationSources {
            XCTAssertTrue(
                catalogOrganizationSources.contains(source),
                "\(source) has an endpoint but no catalog account uses it")
        }
    }

    /// The URL literals in the client file name exactly the allowed hosts.
    func testClientSourceLiteralsMatchTheAllowedHosts() throws {
        let text = try String(
            contentsOf: sources.appendingPathComponent("AccountKit/AccountBalanceClient.swift"),
            encoding: .utf8)
        let lines = text.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        var hosts = Set<String>()
        for line in lines {
            let range = NSRange(line.startIndex..., in: line)
            for match in Self.urlLiteral.matches(in: line, range: range) {
                hosts.insert((line as NSString).substring(with: match.range(at: 1)).lowercased())
            }
        }
        XCTAssertEqual(hosts, AccountBalanceEndpoint.allowedHosts)
    }
}
