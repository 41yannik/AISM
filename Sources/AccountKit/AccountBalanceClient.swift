import Foundation
import DomainCore

/// The documented balance endpoints. One fixed host each; nothing else is
/// ever requested (ADR-021).
public enum AccountBalanceEndpoint {
    public static func url(for source: UsageAccountQuotaSource) -> URL? {
        switch source {
        case .openRouterKey: return URL(string: "https://openrouter.ai/api/v1/key")
        case .deepSeekBalance: return URL(string: "https://api.deepseek.com/user/balance")
        case .moonshotBalance: return URL(string: "https://api.moonshot.ai/v1/users/me/balance")
        case .openCodeGoUsage: return openCodeGoUsageEndpoint
        case .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage, .none: return nil
        }
    }

    /// The documented organization endpoints (ADR-021 amendment, P4). The
    /// cost reports are asked for the current UTC calendar month in daily
    /// buckets; 31 covers any month, and `has_more` is rejected by the
    /// parser. xAI's path carries the user's validated team id.
    public static func url(
        for source: UsageAccountOrganizationSource, teamID: String?, now: Date
    ) -> URL? {
        switch source {
        case .anthropicCostReport:
            var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/cost_report")
            components?.queryItems = [
                URLQueryItem(name: "starting_at", value: rfc3339.string(from: monthStart(now))),
                URLQueryItem(name: "limit", value: "31"),
            ]
            return components?.url
        case .openAICosts:
            var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")
            components?.queryItems = [
                URLQueryItem(name: "start_time", value: String(Int(monthStart(now).timeIntervalSince1970))),
                URLQueryItem(name: "limit", value: "31"),
            ]
            return components?.url
        case .openRouterCredits:
            return URL(string: "https://openrouter.ai/api/v1/credits")
        case .xaiPrepaidBalance:
            guard let teamID = teamID.flatMap(AccountTeamIDValidation.normalized),
                let segment = teamID.addingPercentEncoding(withAllowedCharacters: pathSegmentCharacters)
            else { return nil }
            return URL(string: "https://management-api.x.ai/v1/billing/teams/" + segment + "/prepaid/balance")
        case .cursorTeamSpend:
            return cursorTeamSpendEndpoint
        }
    }

    /// The first instant of `now`'s calendar month, UTC.
    public static func monthStart(_ now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: now)
        return calendar.date(from: parts) ?? now
    }

    private static let rfc3339: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    private static let pathSegmentCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_")
        return set
    }()

    /// The OpenRouter PKCE key exchange (ADR-021 amended decision 4).
    public static let openRouterKeyExchange = URL(string: "https://openrouter.ai/api/v1/auth/keys")

    /// Cursor's documented Team Admin API spend endpoint (`cursor.com/docs/api`).
    public static let cursorTeamSpendEndpoint = URL(string: "https://api.cursor.com/teams/spend")

    /// OpenCode Go's documented usage endpoint (`opencode.ai/docs/console/go/#usage`).
    public static let openCodeGoUsageEndpoint = URL(string: "https://opencode.ai/inference/go/v1/usage")

    public static let allowedHosts: Set<String> = [
        "openrouter.ai", "api.deepseek.com", "api.moonshot.ai",
        "api.anthropic.com", "api.openai.com", "management-api.x.ai",
        "api.cursor.com", "opencode.ai",
    ]

    /// Only HTTPS to an allowlisted host, on the default port, without
    /// credentials in the URL. `opencode.ai` is pinned to the exact Go usage
    /// path because it is the vendor's main site.
    public static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(),
            allowedHosts.contains(host), url.port == nil,
            url.user == nil, url.password == nil
        else { return false }
        if host == "opencode.ai" {
            return url.path == "/inference/go/v1/usage" && url.query == nil && url.fragment == nil
        }
        return true
    }
}

/// How the one secret of a request travels. Every endpoint but Anthropic's
/// reads a Bearer header; Anthropic reads `x-api-key` plus a version.
public enum AccountRequestAuthorization: Equatable, Sendable {
    case bearer(String)
    case anthropicAPIKey(String)
    /// HTTP Basic Auth with the API key as username and an empty password
    /// (`-u YOUR_API_KEY:`, Cursor Admin API).
    case basicUsernameOnly(String)

    public var secret: String {
        switch self {
        case .bearer(let value), .anthropicAPIKey(let value), .basicUsernameOnly(let value):
            return value
        }
    }
}

/// A single authenticated GET, or a fixed documented POST.
/// Injected so tests never touch the network.
public protocol AccountHTTPTransport: Sendable {
    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data)
    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data)
    func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data)
    func postAuthorized(
        _ url: URL, jsonBody: Data, authorization: AccountRequestAuthorization
    ) async throws -> (status: Int, body: Data)
}

public extension AccountHTTPTransport {
    /// A transport that only answers the Bearer form (test doubles) still
    /// sees the secret and the URL; only the real transport shapes headers.
    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {
        try await get(url, bearerToken: authorization.secret)
    }

    /// A transport that does not implement the exchange refuses it without a request.
    func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {
        throw AccountHTTPError.hostNotAllowed
    }

    /// A transport that does not implement authorized POST refuses it without a request.
    func postAuthorized(
        _ url: URL, jsonBody: Data, authorization: AccountRequestAuthorization
    ) async throws -> (status: Int, body: Data) {
        throw AccountHTTPError.hostNotAllowed
    }
}

public enum AccountHTTPError: Error, Equatable {
    case hostNotAllowed
    case notHTTP
}

/// Ephemeral session: no cookies, no cache, no credential storage. A redirect
/// to anything but the same allowlisted host is refused.
public final class URLSessionAccountTransport: NSObject, AccountHTTPTransport,
    URLSessionTaskDelegate, @unchecked Sendable
{
    public static let timeout: TimeInterval = 10
    public static let maxBodyBytes = 64 * 1024

    private let session: URLSession

    public override convenience init() {
        self.init(configuration: .ephemeral)
    }

    /// The session configuration is injectable so tests can answer requests
    /// with a stub protocol and never touch the network.
    init(configuration: URLSessionConfiguration) {
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
        super.init()
    }

    public func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {
        guard AccountBalanceEndpoint.isAllowed(url) else { throw AccountHTTPError.hostNotAllowed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        switch authorization {
        case .bearer(let secret):
            request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        case .anthropicAPIKey(let secret):
            request.setValue(secret, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .basicUsernameOnly(let secret):
            let encoded = Data("\(secret):".utf8).base64EncodedString()
            request.setValue("Basic " + encoded, forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Streamed and cut at the cap: a body is never buffered whole, so an
        // endpoint cannot make the app hold more than `maxBodyBytes`.
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw AccountHTTPError.notHTTP
        }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count >= Self.maxBodyBytes {
                bytes.task.cancel()
                break
            }
        }
        return (http.statusCode, body)
    }

    /// The one unauthenticated POST: the OpenRouter PKCE key exchange to its
    /// fixed URL, with no `Authorization` header, bounded like `get`.
    public func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {
        guard AccountBalanceEndpoint.isAllowed(url), url == AccountBalanceEndpoint.openRouterKeyExchange else {
            throw AccountHTTPError.hostNotAllowed
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = jsonBody
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw AccountHTTPError.notHTTP
        }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count >= Self.maxBodyBytes {
                bytes.task.cancel()
                break
            }
        }
        return (http.statusCode, body)
    }

    /// Bounded authorized POST restricted to Cursor's documented Team Spend API.
    public func postAuthorized(
        _ url: URL, jsonBody: Data, authorization: AccountRequestAuthorization
    ) async throws -> (status: Int, body: Data) {
        guard AccountBalanceEndpoint.isAllowed(url),
            url == AccountBalanceEndpoint.cursorTeamSpendEndpoint,
            case .basicUsernameOnly(let secret) = authorization
        else {
            throw AccountHTTPError.hostNotAllowed
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let encoded = Data("\(secret):".utf8).base64EncodedString()
        request.setValue("Basic " + encoded, forHTTPHeaderField: "Authorization")
        request.httpBody = jsonBody
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw AccountHTTPError.notHTTP
        }
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            if body.count >= Self.maxBodyBytes {
                bytes.task.cancel()
                break
            }
        }
        return (http.statusCode, body)
    }

    public func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        try await get(url, authorization: .bearer(bearerToken))
    }

    /// The Admin API version Anthropic documents for the cost report.
    public static let anthropicVersion = "2023-06-01"

    public func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest?.url?.host?.lowercased(),
            original != "opencode.ai",
            let target = request.url, AccountBalanceEndpoint.isAllowed(target),
            target.host?.lowercased() == original
        else { return nil }
        return request
    }
}

public enum AccountFetchResult: Equatable, Sendable {
    case reading(AccountQuotaReading)
    case unauthorized
    /// 403: key is not entitled to read this quota (e.g. OpenCode without Go plan).
    case forbidden
    /// The endpoint answered and said the balance is not available.
    case unavailable
    case failed
}

/// Fetches and parses one documented balance endpoint.
public struct AccountBalanceFetcher: Sendable {
    private let transport: AccountHTTPTransport

    public init(transport: AccountHTTPTransport = URLSessionAccountTransport()) {
        self.transport = transport
    }

    public func fetch(_ source: UsageAccountQuotaSource, apiKey: String) async -> AccountFetchResult {
        guard let url = AccountBalanceEndpoint.url(for: source),
            let key = AccountKeyValidation.normalized(apiKey)
        else { return .failed }
        guard let (status, body) = try? await transport.get(url, bearerToken: key) else {
            return .failed
        }
        if status == 401 { return .unauthorized }
        if status == 403 {
            return source == .openCodeGoUsage ? .forbidden : .unauthorized
        }
        guard (200..<300).contains(status) else { return .failed }
        switch AccountBalanceParser.interpret(source, body: body) {
        case .reading(let reading): return .reading(reading)
        case .unavailable: return .unavailable
        case nil: return .failed
        }
    }

    /// Exchanges an OpenRouter PKCE code for a key. Returns only the issued
    /// key; any other answer, status or transport error is nil.
    public func exchangeOpenRouterCode(code: String, verifier: String) async -> String? {
        guard let url = AccountBalanceEndpoint.openRouterKeyExchange,
            let (status, body) = try? await transport.post(
                url, jsonBody: OpenRouterPKCE.exchangeBody(code: code, verifier: verifier)),
            (200..<300).contains(status)
        else { return nil }
        return OpenRouterPKCE.exchangedKey(from: body)
    }
}

public enum AccountOrganizationFetchResult: Equatable, Sendable {
    case reading(AccountQuotaReading)
    /// 401: the provider rejected the key.
    case unauthorized
    /// 403: the key is known but may not read this figure (wrong key type
    /// or missing permission).
    case forbidden
    case failed
}

extension AccountBalanceFetcher {
    /// Fetches one documented organization endpoint with the admin or
    /// management key of that account (ADR-021 amendment, P4). `teamID` is
    /// only read for xAI; an invalid one is never sent.
    public func fetchOrganization(
        _ source: UsageAccountOrganizationSource, key: String, teamID: String?, now: Date
    ) async -> AccountOrganizationFetchResult {
        guard let url = AccountBalanceEndpoint.url(for: source, teamID: teamID, now: now),
            let secret = AccountKeyValidation.normalized(key)
        else { return .failed }
        let response: (status: Int, body: Data)?
        if source == .cursorTeamSpend {
            response = try? await transport.postAuthorized(
                url, jsonBody: Data("{}".utf8), authorization: .basicUsernameOnly(secret))
        } else {
            let authorization: AccountRequestAuthorization =
                source == .anthropicCostReport
                ? .anthropicAPIKey(secret) : .bearer(secret)
            response = try? await transport.get(url, authorization: authorization)
        }
        guard let (status, body) = response else {
            return .failed
        }
        if status == 401 { return .unauthorized }
        if status == 403 { return .forbidden }
        guard (200..<300).contains(status) else { return .failed }
        guard
            let reading = AccountBalanceParser.parseOrganization(
                source, body: body, from: AccountBalanceEndpoint.monthStart(now), to: now)
        else { return .failed }
        return .reading(reading)
    }
}

public enum AccountBalanceInterpretation: Equatable, Sendable {
    case reading(AccountQuotaReading)
    /// DeepSeek `is_available: false`. The body may still list amounts.
    /// Those amounts are not a current balance.
    case unavailable
}

/// Strict parsers: anything that does not match the documented shape is nil,
/// never a partial value.
public enum AccountBalanceParser {
    public static func interpret(
        _ source: UsageAccountQuotaSource, body: Data
    ) -> AccountBalanceInterpretation? {
        if source == .deepSeekBalance {
            guard let object = jsonObject(body) else { return nil }
            if bool(object["is_available"]) == false { return .unavailable }
        }
        return parse(source, body: body).map { .reading($0) }
    }

    private static func jsonObject(_ body: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }
    public static func parse(_ source: UsageAccountQuotaSource, body: Data) -> AccountQuotaReading? {
        guard let object = jsonObject(body) else { return nil }
        switch source {
        case .openRouterKey: return openRouter(object)
        case .deepSeekBalance: return deepSeek(object)
        case .moonshotBalance: return moonshot(object)
        case .openCodeGoUsage: return openCodeGoUsage(object)
        case .claudeStatusLine, .codexRollout, .antigravityStatusLine, .museUsage, .none: return nil
        }
    }

    /// OpenCode Go (`GET https://opencode.ai/inference/go/v1/usage`):
    /// `{"usage": {"rolling": …, "weekly": …, "monthly": …}}`.
    /// All three documented meters must parse cleanly; any missing or malformed
    /// meter fails the entire reading so an exhausted limit is never hidden.
    static func openCodeGoUsage(_ object: [String: Any]) -> AccountQuotaReading? {
        guard let usage = object["usage"] as? [String: Any],
            let rolling = parseOpenCodeWindow(usage["rolling"], windowMinutes: 300),
            let weekly = parseOpenCodeWindow(usage["weekly"], windowMinutes: 10_080),
            let monthly = parseOpenCodeMeter(usage["monthly"])
        else { return nil }
        return .goPlanWindows(
            rolling: rolling, weekly: weekly,
            monthlyUsedPercent: monthly.percent, monthlyResetsAt: monthly.resetsAt)
    }

    private static func parseOpenCodeWindow(_ raw: Any?, windowMinutes: Int) -> UsageWindow? {
        guard let meter = parseOpenCodeMeter(raw) else { return nil }
        return UsageWindow(
            validatedPercent: Double(meter.percent),
            windowMinutes: windowMinutes,
            resetsAt: meter.resetsAt)
    }

    private static func parseOpenCodeMeter(_ raw: Any?) -> (percent: Int, resetsAt: Date)? {
        guard let dict = raw as? [String: Any],
            let status = dict["status"] as? String,
            status == "ok" || status == "rate-limited",
            let percent = exactWholePercent(dict["percent"]),
            let rawReset = dict["resetsAt"] as? String,
            let resetsAt = parseISO8601Date(rawReset),
            resetsAt.timeIntervalSince1970 > 0
        else { return nil }
        return (percent, resetsAt)
    }

    private static func exactWholePercent(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double, (0...100).contains(double) else {
            return nil
        }
        return Int(double)
    }

    private static func parseISO8601Date(_ text: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: text) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: text)
    }

    /// `{"data": {"limit", "limit_remaining", "limit_reset", "usage",
    /// "usage_daily", "usage_weekly", "usage_monthly", …}}` in USD credits.
    /// `usage` is all-time. A resetting cap uses only the matching period
    /// field, and omits "genutzt" when that field is absent.
    static func openRouter(_ object: [String: Any]) -> AccountQuotaReading? {
        guard let data = object["data"] as? [String: Any] else { return nil }
        let reset = (data["limit_reset"] as? String).flatMap(CreditResetPeriod.init(rawValue:))
        let usedKey: String
        switch reset {
        case .daily: usedKey = "usage_daily"
        case .weekly: usedKey = "usage_weekly"
        case .monthly: usedKey = "usage_monthly"
        case nil: usedKey = "usage"
        }
        if ["limit", "limit_remaining", usedKey].contains(where: { invalidNumber(data, key: $0) }) {
            return nil
        }
        let limit = number(data["limit"])
        let remaining = number(data["limit_remaining"])
        let used = number(data[usedKey])
        // A key without a cap sends limit and limit_remaining as null. A
        // remaining amount without a limit is a shape the endpoint does not
        // document; reading it as "no limit set" would claim more than the
        // response says, so it is rejected.
        if limit == nil, remaining != nil { return nil }
        guard limit != nil || used != nil else { return nil }
        return .creditLimit(
            limit: limit, remaining: remaining,
            used: used, currency: "USD", resetPeriod: reset)
    }

    /// Present, not null, and not a non-negative number.
    private static func invalidNumber(_ data: [String: Any], key: String) -> Bool {
        guard let value = data[key], !(value is NSNull) else { return false }
        guard let parsed = number(value), parsed >= 0 else { return true }
        return false
    }

    /// `{"is_available": Bool, "balance_infos": [{"currency", "total_balance", …}]}`;
    /// balances are decimal strings.
    static func deepSeek(_ object: [String: Any]) -> AccountQuotaReading? {
        guard bool(object["is_available"]) == true,
            let infos = object["balance_infos"] as? [[String: Any]]
        else { return nil }
        var money: [AccountMoney] = []
        for info in infos.prefix(4) {
            guard let currency = info["currency"] as? String,
                let total = number(info["total_balance"]),
                let value = AccountMoney(amount: total, currency: currency)
            else { return nil }
            money.append(value)
        }
        return .balance(money)
    }

    /// `{"code": 0, "status": true, "data": {"available_balance", …}}` in USD.
    static func moonshot(_ object: [String: Any]) -> AccountQuotaReading? {
        guard let code = object["code"] as? NSNumber,
            CFGetTypeID(code) != CFBooleanGetTypeID(),
            code.doubleValue == 0,
            bool(object["status"]) == true,
            let data = object["data"] as? [String: Any],
            let available = number(data["available_balance"]),
            let money = AccountMoney(amount: available, currency: "USD")
        else { return nil }
        return .balance([money])
    }

    // MARK: Organization endpoints (ADR-021 amendment, P4)

    /// Strict like the balance parsers: a page that is not complete, a
    /// second currency, a non-numeric amount or a missing field yields nil.
    public static func parseOrganization(
        _ source: UsageAccountOrganizationSource, body: Data, from: Date, to: Date
    ) -> AccountQuotaReading? {
        guard let object = jsonObject(body) else { return nil }
        switch source {
        case .anthropicCostReport: return anthropicCostReport(object, from: from, to: to)
        case .openAICosts: return openAICosts(object, from: from, to: to)
        case .openRouterCredits: return openRouterCredits(object)
        case .xaiPrepaidBalance: return xaiPrepaidBalance(object)
        case .cursorTeamSpend: return cursorTeamSpend(object, to: to)
        }
    }

    /// `{"data": [{"starting_at", "ending_at", "results": [{"currency",
    /// "amount", …}]}], "has_more": Bool, "next_page"}`; `amount` is a decimal
    /// string in the currency's lowest unit (cents). Anthropic documents USD
    /// only, so a report without any result row is a zero in USD.
    static func anthropicCostReport(_ object: [String: Any], from: Date, to: Date) -> AccountQuotaReading? {
        guard bool(object["has_more"]) == false,
            let buckets = object["data"] as? [[String: Any]]
        else { return nil }
        var cents = 0.0
        var currency: String?
        for bucket in buckets {
            guard let results = bucket["results"] as? [[String: Any]] else { return nil }
            for result in results {
                guard let code = result["currency"] as? String,
                    let amount = number(result["amount"])
                else { return nil }
                if let currency, currency != code.uppercased() { return nil }
                currency = code.uppercased()
                cents += amount
            }
        }
        guard let money = AccountMoney(amount: cents / 100, currency: currency ?? "USD") else { return nil }
        return .organizationSpend(amount: money, from: from, to: to)
    }

    /// `{"object": "page", "data": [{"start_time", "end_time", "results":
    /// [{"amount": {"value", "currency"}, …}]}], "has_more": Bool}`; `value`
    /// is a number in the major unit. OpenAI documents USD only, so a page
    /// without any result row is a zero in USD.
    static func openAICosts(_ object: [String: Any], from: Date, to: Date) -> AccountQuotaReading? {
        guard bool(object["has_more"]) == false,
            let buckets = object["data"] as? [[String: Any]]
        else { return nil }
        var total = 0.0
        var currency: String?
        for bucket in buckets {
            guard let results = bucket["results"] as? [[String: Any]] else { return nil }
            for result in results {
                guard let amount = result["amount"] as? [String: Any],
                    let code = amount["currency"] as? String,
                    let value = number(amount["value"])
                else { return nil }
                if let currency, currency != code.uppercased() { return nil }
                currency = code.uppercased()
                total += value
            }
        }
        guard let money = AccountMoney(amount: total, currency: currency ?? "USD") else { return nil }
        return .organizationSpend(amount: money, from: from, to: to)
    }

    /// `{"data": {"total_credits", "total_usage"}}` in USD credits.
    static func openRouterCredits(_ object: [String: Any]) -> AccountQuotaReading? {
        guard let data = object["data"] as? [String: Any],
            let purchased = number(data["total_credits"]), purchased >= 0,
            let used = number(data["total_usage"]), used >= 0,
            let purchasedMoney = AccountMoney(amount: purchased, currency: "USD"),
            let usedMoney = AccountMoney(amount: used, currency: "USD")
        else { return nil }
        return .organizationCredits(purchased: purchasedMoney, used: usedMoney)
    }

    /// `{"total": {"val": "<integer>"}, "changes": […]}`: `val` is a string
    /// of USD cents whose documented sign convention is "negative means
    /// credit", so the balance shown is the negated value. `changes` (invoice
    /// and payment data) is never read.
    static func xaiPrepaidBalance(_ object: [String: Any]) -> AccountQuotaReading? {
        guard let total = object["total"] as? [String: Any],
            let raw = total["val"] as? String,
            let cents = Int64(raw),
            let money = AccountMoney(amount: -Double(cents) / 100, currency: "USD")
        else { return nil }
        return .organizationPrepaidBalance(money)
    }

    /// Cursor `POST /teams/spend`: on-demand `spendCents` per entry of
    /// `teamMemberSpend` in USD cents, since `subscriptionCycleStart` (epoch
    /// milliseconds), on exactly one page (`totalPages` 1).
    /// Member names and e-mails are never read.
    static func cursorTeamSpend(_ object: [String: Any], to: Date) -> AccountQuotaReading? {
        // One page of several is a partial sum, never the team total.
        guard number(object["totalPages"]) == 1 else { return nil }
        // The figure covers Cursor's billing cycle, not the calendar month.
        guard let startMilliseconds = number(object["subscriptionCycleStart"]),
            startMilliseconds >= 1_000_000_000_000, startMilliseconds / 1_000 <= to.timeIntervalSince1970
        else { return nil }
        let from = Date(timeIntervalSince1970: startMilliseconds / 1_000)
        guard let members = object["teamMemberSpend"] as? [[String: Any]] else { return nil }
        var totalCents = 0.0
        for member in members {
            guard let cents = number(member["spendCents"]), cents >= 0 else { return nil }
            totalCents += cents
        }
        guard let money = AccountMoney(amount: totalCents / 100, currency: "USD") else { return nil }
        return .organizationSpend(amount: money, from: from, to: to)
    }

    /// JSON booleans only. An integer `1` is not `true`.
    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// Accepts JSON numbers and decimal strings; rejects booleans.
    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let string = value as? String, let double = Double(string), double.isFinite {
            return double
        }
        return nil
    }
}
