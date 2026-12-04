import XCTest
@testable import AccountKit

/// The balance response is read as a stream and cut at the cap, never
/// buffered whole (X1 finding 7). A stub URL protocol answers; no network.
final class AccountBodyCapTests: XCTestCase {

    final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var chunks = 0
        nonisolated(unsafe) static var chunkSize = 16 * 1024
        nonisolated(unsafe) static var delivered = 0
        nonisolated(unsafe) static var stopped = false
        nonisolated(unsafe) static var answersWithoutHTTP = false
        nonisolated(unsafe) static var failsWithError = false
        nonisolated(unsafe) static var lastHeaders: [String: String] = [:]
        nonisolated(unsafe) static var lastMethod: String?
        nonisolated(unsafe) private var cancelled = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.delivered = 0
            Self.stopped = false
            Self.lastHeaders = request.allHTTPHeaderFields ?? [:]
            Self.lastMethod = request.httpMethod
            if Self.failsWithError {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let response: URLResponse =
                Self.answersWithoutHTTP
                ? URLResponse(
                    url: request.url!, mimeType: "application/json",
                    expectedContentLength: -1, textEncodingName: nil)
                : HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let chunk = Data(repeating: 0x20, count: Self.chunkSize)
            DispatchQueue.global().async { [self] in
                for _ in 0..<Self.chunks {
                    if cancelled { return }
                    client?.urlProtocol(self, didLoad: chunk)
                    Self.delivered += 1
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if !cancelled { client?.urlProtocolDidFinishLoading(self) }
            }
        }

        override func stopLoading() {
            cancelled = true
            Self.stopped = true
        }
    }

    private func transport() -> URLSessionAccountTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSessionAccountTransport(configuration: configuration)
    }

    private let url = URL(string: "https://api.deepseek.com/user/balance")!

    func testABodyLargerThanTheCapIsCutAndTheTransferStopped() async throws {
        StubProtocol.chunks = 200  // 3.2 MB offered
        let result = try await transport().get(url, bearerToken: "sk-test")
        XCTAssertEqual(result.status, 200)
        XCTAssertEqual(result.body.count, URLSessionAccountTransport.maxBodyBytes)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(StubProtocol.stopped, "the task is cancelled once the cap is reached")
        XCTAssertLessThan(StubProtocol.delivered, 100, "the stub was not drained to the end")
    }

    func testASmallBodyIsReturnedWhole() async throws {
        StubProtocol.chunks = 1
        StubProtocol.chunkSize = 100
        defer { StubProtocol.chunkSize = 16 * 1024 }
        let result = try await transport().get(url, bearerToken: "sk-test")
        XCTAssertEqual(result.body.count, 100)
    }

    func testAHostOutsideTheAllowlistIsRefusedBeforeAnyRequest() async {
        StubProtocol.chunks = 1
        StubProtocol.delivered = 0
        do {
            _ = try await transport().get(URL(string: "https://evil.example/x")!, bearerToken: "k")
            XCTFail("must throw")
        } catch {
            XCTAssertEqual(error as? AccountHTTPError, .hostNotAllowed)
        }
        XCTAssertEqual(StubProtocol.delivered, 0)
    }

    /// ADR-021 amendment (P4): Anthropic reads `x-api-key` plus the Admin
    /// API version, never a Bearer header; every other endpoint keeps the
    /// Bearer header. The secret goes into exactly one header either way.
    func testTheAuthorizationFormShapesTheHeaders() async throws {
        StubProtocol.chunks = 1
        StubProtocol.chunkSize = 2
        defer { StubProtocol.chunkSize = 16 * 1024 }
        let anthropic = URL(string: "https://api.anthropic.com/v1/organizations/cost_report")!
        _ = try await transport().get(anthropic, authorization: .anthropicAPIKey("sk-ant-admin01-x"))
        XCTAssertEqual(StubProtocol.lastHeaders["x-api-key"], "sk-ant-admin01-x")
        XCTAssertEqual(StubProtocol.lastHeaders["anthropic-version"], "2023-06-01")
        XCTAssertNil(StubProtocol.lastHeaders["Authorization"])
        XCTAssertEqual(StubProtocol.lastHeaders.values.filter { $0.contains("sk-ant-admin01-x") }.count, 1)

        _ = try await transport().get(url, authorization: .bearer("sk-test"))
        XCTAssertEqual(StubProtocol.lastHeaders["Authorization"], "Bearer sk-test")
        XCTAssertNil(StubProtocol.lastHeaders["x-api-key"])
        XCTAssertNil(StubProtocol.lastHeaders["anthropic-version"])

        _ = try await transport().get(url, bearerToken: "sk-test-2")
        XCTAssertEqual(StubProtocol.lastHeaders["Authorization"], "Bearer sk-test-2")
    }

    /// A response that is not HTTP ends the transfer instead of leaving the
    /// stream open until its timeout.
    func testANonHTTPResponseCancelsTheTransferBeforeThrowing() async throws {
        StubProtocol.chunks = 200
        StubProtocol.answersWithoutHTTP = true
        defer { StubProtocol.answersWithoutHTTP = false }
        do {
            _ = try await transport().get(url, bearerToken: "sk-test")
            XCTFail("must throw")
        } catch {
            XCTAssertEqual(error as? AccountHTTPError, .notHTTP)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(StubProtocol.stopped)
        XCTAssertLessThan(StubProtocol.delivered, 100)
    }

    /// A transport error (connection lost, offline) throws out of the real
    /// session instead of returning an empty body that could parse as a
    /// value or leave the caller waiting.
    func testATransportErrorThrowsOutOfTheRealSession() async throws {
        StubProtocol.chunks = 1
        StubProtocol.failsWithError = true
        defer { StubProtocol.failsWithError = false }
        do {
            _ = try await transport().get(url, bearerToken: "sk-test")
            XCTFail("must throw")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        XCTAssertEqual(StubProtocol.delivered, 0)
    }

    /// End to end through the real transport: an erroring connection becomes
    /// the honest `.failed`, never a reading and never a stuck loading state.
    func testTheFetcherTurnsATransportErrorIntoHonestFailure() async {
        StubProtocol.chunks = 1
        StubProtocol.failsWithError = true
        defer { StubProtocol.failsWithError = false }
        let result = await AccountBalanceFetcher(transport: transport())
            .fetch(.deepSeekBalance, apiKey: "sk-test")
        XCTAssertEqual(result, .failed)
    }

    // MARK: The key-exchange POST (plan P1c)

    /// Only the exchange constant may be posted to, even on an allowlisted host.
    func testAPostToAnyOtherURLIsRefusedBeforeAnyRequest() async throws {
        StubProtocol.chunks = 1
        for raw in [
            "https://openrouter.ai/api/v1/key", "https://openrouter.ai/api/v1/auth/keys/x",
            "https://openrouter.ai/api/v1/auth/keys?x=1", "http://openrouter.ai/api/v1/auth/keys",
            "https://evil.example/api/v1/auth/keys", "https://api.deepseek.com/api/v1/auth/keys",
        ] {
            StubProtocol.delivered = 0
            StubProtocol.lastMethod = nil
            let url = try XCTUnwrap(URL(string: raw), raw)
            do {
                _ = try await transport().post(url, jsonBody: Data("{}".utf8))
                XCTFail("must throw: \(raw)")
            } catch {
                XCTAssertEqual(error as? AccountHTTPError, .hostNotAllowed, raw)
            }
            XCTAssertEqual(StubProtocol.delivered, 0, raw)
            XCTAssertNil(StubProtocol.lastMethod, raw)
        }
    }

    func testTheExchangePostCarriesNoAuthorizationAndIsCut() async throws {
        StubProtocol.chunks = 200
        let url = try XCTUnwrap(AccountBalanceEndpoint.openRouterKeyExchange)
        let result = try await transport().post(url, jsonBody: Data("{}".utf8))
        XCTAssertEqual(StubProtocol.lastMethod, "POST")
        XCTAssertEqual(StubProtocol.lastHeaders["Content-Type"], "application/json")
        XCTAssertNil(StubProtocol.lastHeaders["Authorization"])
        XCTAssertNil(StubProtocol.lastHeaders["x-api-key"])
        XCTAssertEqual(result.body.count, URLSessionAccountTransport.maxBodyBytes)
    }
}
