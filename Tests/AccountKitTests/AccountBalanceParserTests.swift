import XCTest
@testable import AccountKit
import DomainCore

final class AccountBalanceParserTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    /// Shape from the OpenRouter "Get current API key" reference.
    func testOpenRouterKeyWithLimitPassesValuesThrough() {
        let body = data(
            """
            {"data":{"label":"sk-or-v1-au7...890","limit":100,"limit_remaining":74.5,
            "limit_reset":"monthly","usage":100,"usage_monthly":25.5,"is_free_tier":false}}
            """)
        XCTAssertEqual(
            AccountBalanceParser.parse(.openRouterKey, body: body),
            .creditLimit(
                limit: 100, remaining: 74.5, used: 25.5, currency: "USD",
                resetPeriod: .monthly))
    }

    func testOpenRouterKeyWithoutLimitHasNoRemaining() {
        let body = data(#"{"data":{"limit":null,"limit_remaining":null,"limit_reset":null,"usage":3}}"#)
        XCTAssertEqual(
            AccountBalanceParser.parse(.openRouterKey, body: body),
            .creditLimit(limit: nil, remaining: nil, used: 3, currency: "USD", resetPeriod: nil))
    }

    func testOpenRouterPeriodUsesTheMatchingUsageAndDropsABadRemaining() {
        let missingPeriod = data(
            #"{"data":{"limit":10,"limit_remaining":4,"limit_reset":"monthly","usage":99}}"#)
        XCTAssertEqual(
            AccountBalanceParser.parse(.openRouterKey, body: missingPeriod),
            .creditLimit(limit: 10, remaining: 4, used: nil, currency: "USD", resetPeriod: .monthly))
        let badRemaining = data(
            #"{"data":{"limit":10,"limit_remaining":"x","limit_reset":"daily","usage_daily":1}}"#)
        XCTAssertNil(AccountBalanceParser.parse(.openRouterKey, body: badRemaining))
    }

    /// Review finding 2026-10-01: a remaining amount without a limit must
    /// not become "Limit: keines gesetzt".
    func testOpenRouterRejectsRemainingWithoutLimit() {
        XCTAssertNil(
            AccountBalanceParser.parse(
                .openRouterKey, body: data(#"{"data":{"limit_remaining":5}}"#)))
        XCTAssertNil(
            AccountBalanceParser.parse(
                .openRouterKey, body: data(#"{"data":{"limit":null,"limit_remaining":5,"usage":3}}"#)))
    }

    func testOpenRouterRejectsMalformedShapes() {
        for json in [
            #"{"limit":10,"usage":1}"#, #"{"data":{"limit":"x","usage":1}}"#,
            #"{"data":{"limit":-1,"usage":1}}"#,
            #"{"data":{"usage":true}}"#, "not json",
        ] {
            XCTAssertNil(AccountBalanceParser.parse(.openRouterKey, body: data(json)), json)
        }
        XCTAssertEqual(
            AccountBalanceParser.parse(.openRouterKey, body: data(#"{"data":{"limit":10}}"#)),
            .creditLimit(limit: 10, remaining: nil, used: nil, currency: "USD", resetPeriod: nil))
    }

    /// Shape from the DeepSeek "Get User Balance" reference: decimal strings.
    func testDeepSeekBalancesKeepEveryCurrency() {
        let body = data(
            """
            {"is_available":true,"balance_infos":[
            {"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"},
            {"currency":"USD","total_balance":"2.5","granted_balance":"0","topped_up_balance":"2.5"}]}
            """)
        XCTAssertEqual(
            AccountBalanceParser.parse(.deepSeekBalance, body: body),
            .balance([
                AccountMoney(amount: 110, currency: "CNY")!,
                AccountMoney(amount: 2.5, currency: "USD")!,
            ]))
    }

    func testDeepSeekRejectsPartialEntries() {
        let body = data(#"{"is_available":true,"balance_infos":[{"currency":"CNY"}]}"#)
        XCTAssertNil(AccountBalanceParser.parse(.deepSeekBalance, body: body))
        XCTAssertNil(AccountBalanceParser.parse(.deepSeekBalance, body: data(#"{"balance_infos":[]}"#)))
    }

    /// `is_available: false` still lists amounts. Those amounts are not current.
    func testDeepSeekUnavailableKeepsTheAmountsOut() {
        let body = data(
            """
            {"is_available":false,"balance_infos":[
            {"currency":"USD","total_balance":"9.00","granted_balance":"0","topped_up_balance":"9.00"}]}
            """)
        XCTAssertNil(AccountBalanceParser.parse(.deepSeekBalance, body: body))
        XCTAssertEqual(AccountBalanceParser.interpret(.deepSeekBalance, body: body), .unavailable)
        let numeric = data(#"{"is_available":1,"balance_infos":[{"currency":"USD","total_balance":"1"}]}"#)
        XCTAssertNil(AccountBalanceParser.interpret(.deepSeekBalance, body: numeric))
    }

    /// Shape from the Kimi platform "Check Balance" reference.
    func testMoonshotAvailableBalanceInUSD() {
        let body = data(
            """
            {"code":0,"data":{"available_balance":49.58894,"voucher_balance":46.58893,
            "cash_balance":3.00001},"scode":"0x0","status":true}
            """)
        XCTAssertEqual(
            AccountBalanceParser.parse(.moonshotBalance, body: body),
            .balance([AccountMoney(amount: 49.58894, currency: "USD")!]))
    }

    func testMoonshotErrorEnvelopeIsNotABalance() {
        let body = data(#"{"code":1,"data":{"available_balance":5},"status":false}"#)
        XCTAssertNil(AccountBalanceParser.parse(.moonshotBalance, body: body))
        let bridged = data(#"{"code":0.4,"status":1,"data":{"available_balance":5}}"#)
        XCTAssertNil(AccountBalanceParser.parse(.moonshotBalance, body: bridged))
        let booleanZero = data(#"{"code":false,"status":true,"data":{"available_balance":5}}"#)
        XCTAssertNil(AccountBalanceParser.parse(.moonshotBalance, body: booleanZero))
    }

    func testSourcesWithoutAnEndpointNeverParse() {
        for source in [UsageAccountQuotaSource.none, .claudeStatusLine, .codexRollout] {
            XCTAssertNil(AccountBalanceEndpoint.url(for: source))
            XCTAssertNil(AccountBalanceParser.parse(source, body: data(#"{"data":{"usage":1}}"#)))
        }
    }
}

final class AccountBalanceEndpointTests: XCTestCase {
    func testEveryEndpointIsAllowlistedHTTPS() throws {
        for source in [UsageAccountQuotaSource.openRouterKey, .deepSeekBalance, .moonshotBalance] {
            let url = try XCTUnwrap(AccountBalanceEndpoint.url(for: source))
            XCTAssertTrue(AccountBalanceEndpoint.isAllowed(url), url.absoluteString)
        }
    }

    func testForeignHostsSchemesPortsAndUserInfoAreRefused() throws {
        for raw in [
            "http://openrouter.ai/api/v1/key", "https://evil.example/api",
            "https://openrouter.ai:8443/api/v1/key",
            "https://user:pw@api.deepseek.com/user/balance",
            "https://api.deepseek.com.evil.example/user/balance",
        ] {
            XCTAssertFalse(AccountBalanceEndpoint.isAllowed(try XCTUnwrap(URL(string: raw))), raw)
        }
    }
}

private final class StubTransport: AccountHTTPTransport, @unchecked Sendable {
    let status: Int
    let body: Data
    private(set) var requests: [(URL, String)] = []

    init(status: Int, body: String) {
        self.status = status
        self.body = Data(body.utf8)
    }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        requests.append((url, bearerToken))
        return (status, body)
    }
}

private final class ThrowingTransport: AccountHTTPTransport, @unchecked Sendable {
    enum TestTransportError: Error { case connectionLost }
    private(set) var requests = 0

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        requests += 1
        throw TestTransportError.connectionLost
    }
}

final class AccountBalanceFetcherTests: XCTestCase {
    func testSuccessfulFetchSendsOnlyTheNormalizedKeyToTheEndpoint() async throws {
        let transport = StubTransport(status: 200, body: #"{"data":{"limit":null,"usage":1}}"#)
        let result = await AccountBalanceFetcher(transport: transport)
            .fetch(.openRouterKey, apiKey: "  sk-or-test  ")
        XCTAssertEqual(
            result,
            .reading(
                .creditLimit(
                    limit: nil, remaining: nil, used: 1, currency: "USD", resetPeriod: nil)))
        XCTAssertEqual(transport.requests.first?.0.absoluteString, "https://openrouter.ai/api/v1/key")
        XCTAssertEqual(transport.requests.first?.1, "sk-or-test")
    }

    func testRejectedKeyIsUnauthorizedAndServerErrorsFail() async {
        let unauthorized = await AccountBalanceFetcher(transport: StubTransport(status: 401, body: "{}"))
            .fetch(.deepSeekBalance, apiKey: "sk-x")
        XCTAssertEqual(unauthorized, .unauthorized)
        let unavailable = await AccountBalanceFetcher(
            transport: StubTransport(status: 200, body: #"{"is_available":false,"balance_infos":[]}"#)
        )
        .fetch(.deepSeekBalance, apiKey: "sk-x")
        XCTAssertEqual(unavailable, .unavailable)
        let failed = await AccountBalanceFetcher(transport: StubTransport(status: 500, body: "{}"))
            .fetch(.deepSeekBalance, apiKey: "sk-x")
        XCTAssertEqual(failed, .failed)
    }

    func testInvalidKeyIsNeverSent() async {
        let transport = StubTransport(status: 200, body: "{}")
        let result = await AccountBalanceFetcher(transport: transport)
            .fetch(.moonshotBalance, apiKey: "line\nbreak")
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    /// A key that is blank after trimming is no key: the request never
    /// leaves the Mac, so "no stored key" cannot become a fetch (ADR-021 §4).
    func testABlankKeyIsNeverSent() async {
        let transport = StubTransport(status: 200, body: "{}")
        let result = await AccountBalanceFetcher(transport: transport)
            .fetch(.deepSeekBalance, apiKey: "   ")
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    /// A timeout or any transport error ends in `.failed` (the card shows
    /// the failure note, the throttle is released and the next open retries);
    /// never in a reading and never in a state the UI could wait on forever.
    func testATimeoutOrTransportErrorFailsWithoutAReading() async {
        let transport = ThrowingTransport()
        let result = await AccountBalanceFetcher(transport: transport)
            .fetch(.deepSeekBalance, apiKey: "sk-x")
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(transport.requests, 1)

        let organization = await AccountBalanceFetcher(transport: ThrowingTransport())
            .fetchOrganization(.openRouterCredits, key: "k", teamID: nil, now: Date())
        XCTAssertEqual(organization, .failed)
    }

    /// 429 says "try later" (`.failed`), 401 and 403 say "reconnect" (`.unauthorized`):
    /// the two failure families stay apart in the UI state.
    func testRateLimitingAndRejectionAreDifferentStates() async {
        let rateLimited = await AccountBalanceFetcher(transport: StubTransport(status: 429, body: "{}"))
            .fetch(.openRouterKey, apiKey: "sk-x")
        XCTAssertEqual(rateLimited, .failed)
        for status in [403, 401] {
            let rejected = await AccountBalanceFetcher(transport: StubTransport(status: status, body: "{}"))
                .fetch(.openRouterKey, apiKey: "sk-x")
            XCTAssertEqual(rejected, .unauthorized, "status \(status)")
        }
    }

    /// A 200 that is not the documented JSON shape is never a number.
    func testAMalformedSuccessBodyFailsClosed() async {
        for body in ["<html>gateway error</html>", "not json", #"{"data":[]}"#] {
            let result = await AccountBalanceFetcher(
                transport: StubTransport(status: 200, body: body)
            )
            .fetch(.openRouterKey, apiKey: "sk-x")
            XCTAssertEqual(result, .failed, body)
        }
    }

    /// Phase 3 (OpenCode Go): documented 3-meter contract with `ok` and
    /// `rate-limited`, whole-number percent 0...100, strict all-3-present rule,
    /// fractional + whole-second `resetsAt`, HTTP 401/403/404 mapping, and
    /// same-host + cross-host redirect refusal.
    func testOpenCodeGoUsageParserFetcherAndRedirectBoundary() async throws {
        let validJSON = """
            {
              "usage": {
                "rolling": { "status": "ok", "percent": 1, "resetsAt": "2026-11-25T17:15:45.084Z" },
                "weekly":  { "status": "rate-limited", "percent": 100, "resetsAt": "2026-11-30T00:00:00Z" },
                "monthly": { "status": "ok", "percent": 44, "resetsAt": "2026-12-01T00:00:00.000Z" }
              }
            }
            """
        guard
            case .goPlanWindows(let rolling, let weekly, let monthlyPct, let monthlyReset)? =
                AccountBalanceParser.parse(.openCodeGoUsage, body: Data(validJSON.utf8))
        else {
            return XCTFail("expected valid OpenCode Go 3-window reading")
        }
        XCTAssertEqual(rolling.windowMinutes, 300)
        XCTAssertEqual(rolling.usedPercent, 1)
        XCTAssertEqual(weekly.windowMinutes, 10_080)
        XCTAssertEqual(weekly.usedPercent, 100)
        XCTAssertEqual(monthlyPct, 44)
        XCTAssertGreaterThan(monthlyReset.timeIntervalSince1970, 0)

        // Omitting any one of the three meters fails closed (`nil`).
        let missingRolling = """
            {"usage":{"weekly":{"status":"ok","percent":10,"resetsAt":"2026-11-30T00:00:00Z"},
            "monthly":{"status":"ok","percent":20,"resetsAt":"2026-12-01T00:00:00Z"}}}
            """
        let missingWeekly = """
            {"usage":{"rolling":{"status":"ok","percent":10,"resetsAt":"2026-11-25T17:15:45Z"},
            "monthly":{"status":"ok","percent":20,"resetsAt":"2026-12-01T00:00:00Z"}}}
            """
        let missingMonthly = """
            {"usage":{"rolling":{"status":"ok","percent":10,"resetsAt":"2026-11-25T17:15:45Z"},
            "weekly":{"status":"ok","percent":20,"resetsAt":"2026-11-30T00:00:00Z"}}}
            """
        // Mixed validity, unknown status, fractional percent (42.5), boolean, out-of-range.
        let unknownStatus = validJSON.replacingOccurrences(of: "rate-limited", with: "exceeded")
        let fractionalPercent = validJSON.replacingOccurrences(of: "\"percent\": 44", with: "\"percent\": 42.5")
        let boolPercent = validJSON.replacingOccurrences(of: "\"percent\": 1,", with: "\"percent\": true,")
        let over100 = validJSON.replacingOccurrences(of: "\"percent\": 100", with: "\"percent\": 101")
        for bad in [missingRolling, missingWeekly, missingMonthly, unknownStatus, fractionalPercent, boolPercent, over100] {
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(bad.utf8)), "fixture must be valid JSON: \(bad)")
            XCTAssertNil(AccountBalanceParser.parse(.openCodeGoUsage, body: Data(bad.utf8)), bad)
        }

        // Request boundary: exact URL and Bearer header.
        let transport = StubTransport(status: 200, body: validJSON)
        let ok = await AccountBalanceFetcher(transport: transport)
            .fetch(.openCodeGoUsage, apiKey: "oc-go-secret")
        if case .reading(.goPlanWindows) = ok {} else { XCTFail("expected reading, got \(ok)") }
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(
            transport.requests.first?.0.absoluteString,
            "https://opencode.ai/inference/go/v1/usage")
        XCTAssertEqual(transport.requests.first?.1, "oc-go-secret")

        // Distinct HTTP 401 / 403 / 404 mapping.
        let r401 = await AccountBalanceFetcher(transport: StubTransport(status: 401, body: "{}"))
            .fetch(.openCodeGoUsage, apiKey: "oc-go-secret")
        let r403 = await AccountBalanceFetcher(transport: StubTransport(status: 403, body: "{}"))
            .fetch(.openCodeGoUsage, apiKey: "oc-go-secret")
        let r404 = await AccountBalanceFetcher(transport: StubTransport(status: 404, body: "{}"))
            .fetch(.openCodeGoUsage, apiKey: "oc-go-secret")
        XCTAssertEqual(r401, .unauthorized)
        XCTAssertEqual(r403, .forbidden)
        XCTAssertEqual(r404, .failed)

        // Both same-host and cross-host redirects on `opencode.ai` are refused (`nil`).
        let urlTransport = URLSessionAccountTransport()
        let session = URLSession(configuration: .ephemeral)
        let origURL = URL(string: "https://opencode.ai/inference/go/v1/usage")!
        let task = session.dataTask(with: origURL)
        let redirectResponse = HTTPURLResponse(
            url: origURL, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let sameHost = URLRequest(url: origURL)
        let crossHost = URLRequest(url: URL(string: "https://evil.example/usage")!)
        let sameResult = await urlTransport.urlSession(
            session, task: task, willPerformHTTPRedirection: redirectResponse, newRequest: sameHost)
        let crossResult = await urlTransport.urlSession(
            session, task: task, willPerformHTTPRedirection: redirectResponse, newRequest: crossHost)
        XCTAssertNil(sameResult, "same-host redirect to allowed opencode.ai URL must still be refused")
        XCTAssertNil(crossResult, "cross-host redirect on opencode.ai must be refused")
        XCTAssertFalse(
            AccountBalanceEndpoint.isAllowed(
                URL(string: "https://opencode.ai/inference/go/v1/usage#frag")!))
        session.invalidateAndCancel()
    }
}

/// Answers only the key-exchange POST and records what it was sent.
private final class ExchangeTransport: AccountHTTPTransport, @unchecked Sendable {
    let status: Int
    let body: Data
    private(set) var posts: [(url: URL, body: Data)] = []
    private(set) var gets = 0

    init(status: Int, body: String) {
        self.status = status
        self.body = Data(body.utf8)
    }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        gets += 1
        return (500, Data())
    }

    func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {
        posts.append((url, jsonBody))
        return (status, body)
    }
}

/// The OpenRouter PKCE key exchange (plan P1c).
final class OpenRouterKeyExchangeTests: XCTestCase {
    func testTheExchangeSendsOnePostWithThePKCEBodyAndKeepsOnlyTheKey() async throws {
        let transport = ExchangeTransport(status: 200, body: #"{"key":"sk-or-v1-new","user_id":"u-1"}"#)
        let key = await AccountBalanceFetcher(transport: transport)
            .exchangeOpenRouterCode(code: "code-1", verifier: "verifier-1")
        XCTAssertEqual(key, "sk-or-v1-new")
        XCTAssertEqual(transport.posts.count, 1)
        XCTAssertEqual(transport.gets, 0)
        XCTAssertEqual(transport.posts.first?.url.absoluteString, "https://openrouter.ai/api/v1/auth/keys")
        XCTAssertEqual(
            transport.posts.first?.body,
            OpenRouterPKCE.exchangeBody(code: "code-1", verifier: "verifier-1"))
        let sent = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(transport.posts.first?.body)) as? [String: String])
        XCTAssertEqual(
            sent, ["code": "code-1", "code_verifier": "verifier-1", "code_challenge_method": "S256"])
    }

    func testARefusedOrUnreadableExchangeYieldsNoKey() async {
        for (status, body) in [
            (403, #"{"key":"sk-or-v1-new"}"#), (400, "{}"), (500, #"{"key":"sk-or-v1-new"}"#),
            (200, #"{"error":"invalid code"}"#), (200, "not json"),
        ] {
            let key = await AccountBalanceFetcher(transport: ExchangeTransport(status: status, body: body))
                .exchangeOpenRouterCode(code: "c", verifier: "v")
            XCTAssertNil(key, "\(status) \(body)")
        }
    }

    /// The test doubles that only read refuse the POST through the protocol default.
    func testATransportWithoutTheExchangeRefusesIt() async {
        let transport = StubTransport(status: 200, body: #"{"key":"sk-or-v1-new"}"#)
        let key = await AccountBalanceFetcher(transport: transport)
            .exchangeOpenRouterCode(code: "c", verifier: "v")
        XCTAssertNil(key)
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
