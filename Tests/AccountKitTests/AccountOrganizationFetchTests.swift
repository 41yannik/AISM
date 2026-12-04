import XCTest
@testable import AccountKit
import DomainCore

/// ADR-021 amendment (P4): the four documented organization endpoints,
/// their URLs, their parsers and the fetch result mapping. No network.
final class AccountOrganizationEndpointTests: XCTestCase {
    /// 2027-01-15T08:00:00Z
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheCostReportsAskForTheCurrentUTCMonthInDailyBuckets() {
        XCTAssertEqual(
            AccountBalanceEndpoint.url(for: .anthropicCostReport, teamID: nil, now: now)?.absoluteString,
            "https://api.anthropic.com/v1/organizations/cost_report?starting_at=2027-01-01T00:00:00Z&limit=31")
        XCTAssertEqual(
            AccountBalanceEndpoint.url(for: .openAICosts, teamID: nil, now: now)?.absoluteString,
            "https://api.openai.com/v1/organization/costs?start_time=1798761600&limit=31")
        XCTAssertEqual(AccountBalanceEndpoint.monthStart(now), Date(timeIntervalSince1970: 1_798_761_600))
        // The last second of a UTC month still belongs to that month.
        let lateOnTheLastDay = Date(timeIntervalSince1970: 1_798_761_599)
        XCTAssertEqual(
            AccountBalanceEndpoint.monthStart(lateOnTheLastDay),
            Date(timeIntervalSince1970: 1_796_083_200), "2026-12-01T00:00:00Z")
    }

    func testOpenRouterCreditsHaveAFixedURL() {
        XCTAssertEqual(
            AccountBalanceEndpoint.url(for: .openRouterCredits, teamID: "ignored", now: now)?.absoluteString,
            "https://openrouter.ai/api/v1/credits")
    }

    func testTheXAIPathCarriesOnlyAValidatedTeamID() {
        XCTAssertEqual(
            AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: " team_ab-12 ", now: now)?.absoluteString,
            "https://management-api.x.ai/v1/billing/teams/team_ab-12/prepaid/balance")
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: nil, now: now))
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: "", now: now))
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: "../other", now: now))
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: "a/b", now: now))
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: "a?x", now: now))
        XCTAssertNil(AccountBalanceEndpoint.url(for: .xaiPrepaidBalance, teamID: "a#b", now: now))
    }

    func testEveryOrganizationURLIsAllowedAndHTTPS() {
        for source in UsageAccountOrganizationSource.allCases {
            let url = AccountBalanceEndpoint.url(for: source, teamID: "team1", now: now)
            XCTAssertNotNil(url, "\(source)")
            if let url { XCTAssertTrue(AccountBalanceEndpoint.isAllowed(url), "\(source)") }
        }
    }
}

final class AccountOrganizationParserTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }
    private let from = Date(timeIntervalSince1970: 1_798_761_600)
    private let to = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ source: UsageAccountOrganizationSource, _ json: String) -> AccountQuotaReading? {
        AccountBalanceParser.parseOrganization(source, body: data(json), from: from, to: to)
    }

    /// Shape from the Anthropic cost report reference: daily buckets, each
    /// with result rows whose `amount` is a decimal string in cents.
    func testAnthropicSumsTheDailyAmountsOfOneCurrency() {
        let body = """
            {"data":[
              {"starting_at":"2027-01-01T00:00:00Z","ending_at":"2027-01-02T00:00:00Z",
               "results":[{"currency":"USD","amount":"1234.5","workspace_id":"w1","description":"x"},
                          {"currency":"USD","amount":"100","workspace_id":null}]},
              {"starting_at":"2027-01-02T00:00:00Z","ending_at":"2027-01-03T00:00:00Z","results":[]}
            ],"has_more":false,"next_page":null}
            """
        XCTAssertEqual(
            parse(.anthropicCostReport, body),
            .organizationSpend(amount: AccountMoney(amount: 13.345, currency: "USD")!, from: from, to: to))
    }

    func testAnthropicWithoutAnyRowIsZeroUSD() {
        let body = #"{"data":[{"results":[]}],"has_more":false}"#
        XCTAssertEqual(
            parse(.anthropicCostReport, body),
            .organizationSpend(amount: AccountMoney(amount: 0, currency: "USD")!, from: from, to: to))
    }

    func testAnthropicFailsClosedOnMoreDataMixedCurrencyOrBadAmount() {
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{"results":[]}],"has_more":true}"#))
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{"results":[]}]}"#), "has_more missing")
        XCTAssertNil(
            parse(
                .anthropicCostReport,
                """
                {"data":[{"results":[{"currency":"USD","amount":"1"},{"currency":"EUR","amount":"1"}]}],"has_more":false}
                """))
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{"results":[{"currency":"USD","amount":"x"}]}],"has_more":false}"#))
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{"results":[{"amount":"1"}]}],"has_more":false}"#))
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{"results":[{"currency":"USD","amount":true}]}],"has_more":false}"#))
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":[{}],"has_more":false}"#), "bucket without results")
        XCTAssertNil(parse(.anthropicCostReport, #"{"data":{},"has_more":false}"#))
        XCTAssertNil(parse(.anthropicCostReport, "not json"))
    }

    /// Shape from the OpenAI costs reference: `amount.value` is a number in
    /// the major unit, the currency is lower-case.
    func testOpenAISumsTheBucketAmounts() {
        let body = """
            {"object":"page","data":[
              {"object":"bucket","start_time":1798761600,"end_time":1798848000,
               "results":[{"object":"organization.costs.result","amount":{"value":0.5,"currency":"usd"},"line_item":null,"project_id":null}]},
              {"object":"bucket","start_time":1798848000,"end_time":1798934400,
               "results":[{"object":"organization.costs.result","amount":{"value":1.25,"currency":"usd"}}]}
            ],"has_more":false,"next_page":null}
            """
        XCTAssertEqual(
            parse(.openAICosts, body),
            .organizationSpend(amount: AccountMoney(amount: 1.75, currency: "USD")!, from: from, to: to))
    }

    func testOpenAIFailsClosedOnMoreDataMixedCurrencyOrBadAmount() {
        XCTAssertNil(parse(.openAICosts, #"{"data":[],"has_more":true}"#))
        XCTAssertNil(
            parse(
                .openAICosts,
                """
                {"data":[{"results":[{"amount":{"value":1,"currency":"usd"}},{"amount":{"value":1,"currency":"eur"}}]}],"has_more":false}
                """))
        XCTAssertNil(parse(.openAICosts, #"{"data":[{"results":[{"amount":{"value":"x","currency":"usd"}}]}],"has_more":false}"#))
        XCTAssertNil(parse(.openAICosts, #"{"data":[{"results":[{"amount":{"value":1}}]}],"has_more":false}"#))
        XCTAssertNil(parse(.openAICosts, #"{"data":[{"results":[{"amount":1}]}],"has_more":false}"#))
        XCTAssertEqual(
            parse(.openAICosts, #"{"data":[],"has_more":false}"#),
            .organizationSpend(amount: AccountMoney(amount: 0, currency: "USD")!, from: from, to: to))
    }

    /// Shape from the OpenRouter credits reference.
    func testOpenRouterCreditsPassBothValuesThrough() {
        XCTAssertEqual(
            parse(.openRouterCredits, #"{"data":{"total_credits":50,"total_usage":12.25}}"#),
            .organizationCredits(
                purchased: AccountMoney(amount: 50, currency: "USD")!,
                used: AccountMoney(amount: 12.25, currency: "USD")!))
        XCTAssertNil(parse(.openRouterCredits, #"{"data":{"total_credits":50}}"#))
        XCTAssertNil(parse(.openRouterCredits, #"{"data":{"total_credits":-1,"total_usage":0}}"#))
        XCTAssertNil(parse(.openRouterCredits, #"{"data":{"total_credits":true,"total_usage":0}}"#))
        XCTAssertNil(parse(.openRouterCredits, #"{"total_credits":50,"total_usage":1}"#))
    }

    /// xAI reports `total.val` as a string of USD cents, negative meaning
    /// credit; the shown balance is the negated value. Nothing else of the
    /// body (invoices, payment data) is read.
    func testXAIPrepaidBalanceNegatesTheDocumentedCentsString() {
        let body = #"{"changes":[{"changeOrigin":"TOPUP","amount":"-1000","invoiceId":"in_1"}],"total":{"val":"-1050"}}"#
        XCTAssertEqual(
            parse(.xaiPrepaidBalance, body),
            .organizationPrepaidBalance(AccountMoney(amount: 10.5, currency: "USD")!))
        XCTAssertEqual(
            parse(.xaiPrepaidBalance, #"{"total":{"val":"250"}}"#),
            .organizationPrepaidBalance(AccountMoney(amount: -2.5, currency: "USD")!))
        XCTAssertEqual(
            parse(.xaiPrepaidBalance, #"{"total":{"val":"0"}}"#),
            .organizationPrepaidBalance(AccountMoney(amount: 0, currency: "USD")!))
    }

    func testXAIFailsClosedOnAnythingButAnIntegerString() {
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"total":{"val":-1050}}"#), "a number is not the documented string")
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"total":{"val":"10.50"}}"#))
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"total":{"val":"abc"}}"#))
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"total":{}}"#))
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"changes":[]}"#))
        XCTAssertNil(parse(.xaiPrepaidBalance, #"{"total":"-1050"}"#))
    }
}

/// Records which authorization form the fetcher chose.
private final class AuthorizationRecordingTransport: AccountHTTPTransport, @unchecked Sendable {
    let status: Int
    let body: Data
    private(set) var requests: [(URL, AccountRequestAuthorization)] = []

    init(status: Int, body: String) {
        self.status = status
        self.body = Data(body.utf8)
    }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        XCTFail("the organization fetch must use the authorization form")
        return (status, body)
    }

    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {
        requests.append((url, authorization))
        return (status, body)
    }

    func postAuthorized(
        _ url: URL, jsonBody: Data, authorization: AccountRequestAuthorization
    ) async throws -> (status: Int, body: Data) {
        requests.append((url, authorization))
        return (status, body)
    }
}

/// A double that only knows the Bearer form, like every pre-amendment test
/// transport: the protocol's default forwards the secret to it.
private final class BearerOnlyTransport: AccountHTTPTransport, @unchecked Sendable {
    private(set) var tokens: [String] = []

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        tokens.append(bearerToken)
        return (200, Data(#"{"data":{"total_credits":1,"total_usage":0}}"#.utf8))
    }
}

final class AccountOrganizationFetcherTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAnthropicIsAskedWithTheAPIKeyHeaderAndTheOthersWithBearer() async {
        let anthropic = AuthorizationRecordingTransport(status: 200, body: #"{"data":[],"has_more":false}"#)
        _ = await AccountBalanceFetcher(transport: anthropic)
            .fetchOrganization(.anthropicCostReport, key: " sk-ant-admin01-x ", teamID: nil, now: now)
        XCTAssertEqual(anthropic.requests.count, 1)
        XCTAssertEqual(anthropic.requests.first?.1, .anthropicAPIKey("sk-ant-admin01-x"))
        XCTAssertEqual(anthropic.requests.first?.0.host, "api.anthropic.com")

        let openai = AuthorizationRecordingTransport(status: 200, body: #"{"data":[],"has_more":false}"#)
        _ = await AccountBalanceFetcher(transport: openai)
            .fetchOrganization(.openAICosts, key: "sk-admin-x", teamID: nil, now: now)
        XCTAssertEqual(openai.requests.first?.1, .bearer("sk-admin-x"))

        let xai = AuthorizationRecordingTransport(status: 200, body: #"{"total":{"val":"-100"}}"#)
        let result = await AccountBalanceFetcher(transport: xai)
            .fetchOrganization(.xaiPrepaidBalance, key: "xai-mgmt", teamID: "team1", now: now)
        XCTAssertEqual(xai.requests.first?.1, .bearer("xai-mgmt"))
        XCTAssertEqual(xai.requests.first?.0.path, "/v1/billing/teams/team1/prepaid/balance")
        XCTAssertEqual(result, .reading(.organizationPrepaidBalance(AccountMoney(amount: 1, currency: "USD")!)))
    }

    func testTheReadingCarriesTheAskedPeriod() async {
        let transport = AuthorizationRecordingTransport(
            status: 200, body: #"{"data":[{"results":[{"currency":"USD","amount":"100"}]}],"has_more":false}"#)
        let result = await AccountBalanceFetcher(transport: transport)
            .fetchOrganization(.anthropicCostReport, key: "k", teamID: nil, now: now)
        XCTAssertEqual(
            result,
            .reading(
                .organizationSpend(
                    amount: AccountMoney(amount: 1, currency: "USD")!,
                    from: Date(timeIntervalSince1970: 1_798_761_600), to: now)))
    }

    func testStatusesMapToUnauthorizedForbiddenAndFailed() async {
        for (status, expected) in [
            (401, AccountOrganizationFetchResult.unauthorized), (403, .forbidden),
            (404, .failed), (500, .failed), (200, .failed),
        ] {
            let transport = AuthorizationRecordingTransport(status: status, body: "{}")
            let result = await AccountBalanceFetcher(transport: transport)
                .fetchOrganization(.openRouterCredits, key: "k", teamID: nil, now: now)
            XCTAssertEqual(result, expected, "status \(status)")
        }
    }

    func testAnInvalidKeyOrTeamIDIsNeverSent() async {
        let transport = AuthorizationRecordingTransport(status: 200, body: "{}")
        let fetcher = AccountBalanceFetcher(transport: transport)
        let blank = await fetcher.fetchOrganization(.openRouterCredits, key: "   ", teamID: nil, now: now)
        XCTAssertEqual(blank, .failed)
        let broken = await fetcher.fetchOrganization(.openRouterCredits, key: "bad\nkey", teamID: nil, now: now)
        XCTAssertEqual(broken, .failed)
        let noTeam = await fetcher.fetchOrganization(.xaiPrepaidBalance, key: "k", teamID: nil, now: now)
        XCTAssertEqual(noTeam, .failed)
        let badTeam = await fetcher.fetchOrganization(.xaiPrepaidBalance, key: "k", teamID: "a/b", now: now)
        XCTAssertEqual(badTeam, .failed)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testABearerOnlyDoubleStillSeesTheSecret() async {
        let transport = BearerOnlyTransport()
        let result = await AccountBalanceFetcher(transport: transport)
            .fetchOrganization(.openRouterCredits, key: "sk-or-mgmt", teamID: nil, now: now)
        XCTAssertEqual(transport.tokens, ["sk-or-mgmt"])
        XCTAssertEqual(
            result,
            .reading(
                .organizationCredits(
                    purchased: AccountMoney(amount: 1, currency: "USD")!, used: AccountMoney(amount: 0, currency: "USD")!)))
    }

    func testCursorTeamSpendUsesBasicAuthPostAndParsesOverallOrMemberCents() async {
        let start = AccountBalanceEndpoint.monthStart(now).addingTimeInterval(-5 * 86_400)
        let cycle = #""subscriptionCycleStart":\#(Int(start.timeIntervalSince1970) * 1_000)"#
        func fetch(_ body: String) async -> (AuthorizationRecordingTransport, AccountOrganizationFetchResult) {
            let transport = AuthorizationRecordingTransport(status: 200, body: body)
            let result = await AccountBalanceFetcher(transport: transport)
                .fetchOrganization(.cursorTeamSpend, key: "key_cursor_team", teamID: nil, now: now)
            return (transport, result)
        }
        let members = #""teamMemberSpend":[{"email":"a@b.c","spendCents":1200},{"spendCents":800}]"#
        let (transport, result) = await fetch("{\(members),\(cycle),\"totalPages\":1}")
        XCTAssertEqual(transport.requests.first?.0.absoluteString, "https://api.cursor.com/teams/spend")
        XCTAssertEqual(transport.requests.first?.1, .basicUsernameOnly("key_cursor_team"))
        XCTAssertEqual(
            result,
            .reading(
                .organizationSpend(
                    amount: AccountMoney(amount: 20.0, currency: "USD")!, from: start, to: now)))
        for body in [
            "{\(members),\"totalPages\":1}", "{\(members),\(cycle)}",
            "{\(members),\"totalPages\":1,\"subscriptionCycleStart\":1700000000}",
            "{\(members),\(cycle),\"totalPages\":2}",
            "{\(members),\(cycle),\"totalPages\":\"many\"}",
            "{\"overallSpendCents\":4250,\(cycle),\"totalPages\":1}",
            "{\(members),\"totalPages\":1,\"subscriptionCycleStart\":99999999999999}",
        ] {
            let failed = await fetch(body).1
            XCTAssertEqual(failed, .failed, body)
        }
    }
}
