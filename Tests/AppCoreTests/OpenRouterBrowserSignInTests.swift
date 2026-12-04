import AccountKit
@testable import AppCore
import DomainCore
import Foundation
import XCTest

/// Answers the PKCE exchange and the key check and records every request,
/// so a test sees exactly what left the model.
private final class SignInTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let exchangeStatus: Int
    private let exchangeBody: String
    private var postLog: [(url: URL, body: Data)] = []
    private var getLog: [(url: URL, authorization: AccountRequestAuthorization)] = []

    private let holdExchange: ExchangeHold?

    init(
        exchangeStatus: Int = 200, exchangeBody: String = #"{"key":"sk-or-v1-issued-0001"}"#,
        holdExchange: ExchangeHold? = nil
    ) {
        self.exchangeStatus = exchangeStatus
        self.exchangeBody = exchangeBody
        self.holdExchange = holdExchange
    }

    var posts: [(url: URL, body: Data)] { lock.withLock { postLog } }
    var gets: [(url: URL, authorization: AccountRequestAuthorization)] { lock.withLock { getLog } }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        try await get(url, authorization: .bearer(bearerToken))
    }

    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {
        lock.withLock { getLog.append((url, authorization)) }
        let body = #"{"data":{"limit":20,"limit_remaining":7.15,"usage":12.85}}"#
        return (200, Data(body.utf8))
    }

    func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {
        lock.withLock { postLog.append((url, jsonBody)) }
        await holdExchange?.wait()
        return (exchangeStatus, Data(exchangeBody.utf8))
    }
}

/// Holds the exchange answer until the test releases it.
private final class ExchangeHold: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    var isWaiting: Bool { lock.withLock { waiter != nil } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if released {
                lock.unlock()
                continuation.resume()
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        released = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume()
    }
}

/// The loopback listener stand-in: it records the state it was started
/// with and answers once with the given result, or waits for `cancel`.
private final class FakeListener: @unchecked Sendable {
    private let lock = NSLock()
    private let answer: OAuthLoopbackResult?
    private let holdAnswer: ExchangeHold?
    private var waiter: CheckedContinuation<OAuthLoopbackResult, Never>?
    private var cancelled = false
    private var startedStates: [String] = []
    private var cancels = 0

    /// With `holdAnswer`, the answer is already taken and only delivered
    /// once released; a cancel meanwhile changes nothing, like the real
    /// listener after its first result.
    init(answer: OAuthLoopbackResult?, holdAnswer: ExchangeHold? = nil) {
        self.answer = answer
        self.holdAnswer = holdAnswer
    }

    var states: [String] { lock.withLock { startedStates } }
    var cancelCount: Int { lock.withLock { cancels } }

    func start(_ state: String) -> OAuthLoopbackHandle {
        lock.withLock { startedStates.append(state) }
        return OAuthLoopbackHandle(
            port: 51_234, result: { await self.result() }, cancel: { self.cancel() })
    }

    private func result() async -> OAuthLoopbackResult {
        if let answer {
            await holdAnswer?.wait()
            return answer
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<OAuthLoopbackResult, Never>) in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(returning: .cancelled)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    private func cancel() {
        lock.lock()
        cancels += 1
        cancelled = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume(returning: .cancelled)
    }
}

/// OpenRouter's browser sign-in (ADR-021 amended decision 4, plan P1d):
/// one listener, one browser open with the same `state`, one exchange, and
/// the issued key stored and checked like a typed one. Every other ending
/// stores nothing and says why.
@MainActor
final class OpenRouterBrowserSignInTests: XCTestCase {
    private var opened: [(port: UInt16, challenge: String, state: String)] = []

    private func makeModel(
        secrets: InMemorySecretStore, transport: SignInTransport, listener: FakeListener?,
        opens: Bool = true, startListener: ((String) async -> OAuthLoopbackHandle?)? = nil
    ) async -> AccountsModel {
        let model = AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: transport),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .launchFailed },
                startOAuthListener: { state in
                    if let startListener { return await startListener(state) }
                    return listener?.start(state)
                },
                openOpenRouterSignIn: { port, challenge, state in
                    self.opened.append((port, challenge, state))
                    return opens
                }))
        await model.performRefresh(force: true)
        return model
    }

    func testASuccessfulSignInStoresOneKeyAndChecksItOnce() async throws {
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let listener = FakeListener(answer: .code("auth-code-1"))
        let model = await makeModel(secrets: secrets, transport: transport, listener: listener)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .signedOut)
        XCTAssertTrue(model.canSignInWithBrowser("openrouter"))

        let stored = await model.signInWithBrowser(for: "openrouter")

        XCTAssertTrue(stored)
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-v1-issued-0001")
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        // The browser got the same state the listener checks for.
        XCTAssertEqual(listener.states.count, 1)
        XCTAssertEqual(opened.map(\.state), listener.states)
        XCTAssertEqual(opened.first?.port, 51_234)
        // One exchange with the code, one key check with the issued key.
        XCTAssertEqual(transport.posts.map(\.url), [AccountBalanceEndpoint.openRouterKeyExchange])
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(transport.posts.first?.body)) as? [String: String])
        XCTAssertEqual(body["code"], "auth-code-1")
        XCTAssertEqual(body["code_challenge_method"], "S256")
        let keyChecks = transport.gets.filter { $0.url.path == "/api/v1/key" }
        XCTAssertEqual(keyChecks.count, 1)
        XCTAssertEqual(keyChecks.first?.authorization, .bearer("sk-or-v1-issued-0001"))
        XCTAssertTrue(model.browserSigningIn.isEmpty)
        XCTAssertFalse(model.canSignInWithBrowser("openrouter"), "a stored key offers no second sign-in")
    }

    func testEveryEndingWithoutAKeyStoresNothingAndSaysWhy() async throws {
        let cases: [(OAuthLoopbackResult, Int, String)] = [
            (.expired, 200, "OpenRouter: Anmeldung nach 10 Minuten beendet. Erneut versuchen."),
            (
                .failed(.wrongRequest), 200,
                "OpenRouter: Anmeldung fehlgeschlagen. Die Rückmeldung aus dem Browser gehört nicht "
                    + "zu dieser Anmeldung. Erneut versuchen."
            ),
            (.failed(.listenerFailed), 200, "OpenRouter: Anmeldung fehlgeschlagen. Erneut versuchen."),
            (.code("auth-code-1"), 403, "OpenRouter: Anmeldung fehlgeschlagen. Schlüssel konnte nicht abgerufen werden. Erneut versuchen."),
        ]
        for (answer, exchangeStatus, message) in cases {
            opened = []
            let secrets = InMemorySecretStore()
            let transport = SignInTransport(exchangeStatus: exchangeStatus)
            let model = await makeModel(
                secrets: secrets, transport: transport, listener: FakeListener(answer: answer))
            let stored = await model.signInWithBrowser(for: "openrouter")
            XCTAssertFalse(stored, "\(answer)")
            XCTAssertNil(try secrets.secret(for: "openrouter"), "\(answer)")
            XCTAssertEqual(model.actionMessage(for: "openrouter"), message, "\(answer)")
            XCTAssertTrue(model.browserSigningIn.isEmpty, "\(answer)")
            XCTAssertTrue(transport.gets.isEmpty, "\(answer): no key, no key check")
            XCTAssertEqual(model.account(id: "openrouter")?.signIn, .signedOut, "\(answer)")
        }
    }

    func testCancelEndsThePendingSignInAndStoresNothing() async throws {
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let listener = FakeListener(answer: nil)
        let model = await makeModel(secrets: secrets, transport: transport, listener: listener)
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        let deadline = Date().addingTimeInterval(5)
        while opened.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(model.browserSigningIn.contains("openrouter"))
        XCTAssertFalse(model.canSignInWithBrowser("openrouter"), "no second flow while one waits")

        model.cancelBrowserSignIn("openrouter")
        let stored = await flow.value

        XCTAssertFalse(stored)
        XCTAssertEqual(listener.cancelCount, 1)
        XCTAssertNil(try secrets.secret(for: "openrouter"))
        XCTAssertTrue(transport.posts.isEmpty)
        XCTAssertEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)
    }

    /// A key typed while the browser waits ends the flow and stays; one
    /// typed during the exchange is never overwritten by the issued key.
    func testATypedKeyWinsOverAPendingBrowserSignIn() async throws {
        let waiting = FakeListener(answer: nil)
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let model = await makeModel(secrets: secrets, transport: transport, listener: waiting)
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { !self.opened.isEmpty }
        let saved = await model.saveAPIKey("sk-or-v1-typed-0002", for: "openrouter")
        XCTAssertTrue(saved)
        let ended = await flow.value
        XCTAssertFalse(ended)
        XCTAssertEqual(waiting.cancelCount, 1)
        XCTAssertTrue(transport.posts.isEmpty)
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-v1-typed-0002")
        XCTAssertNotEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)

        opened = []
        let hold = ExchangeHold()
        let racing = SignInTransport(holdExchange: hold)
        let raceSecrets = InMemorySecretStore()
        let raceModel = await makeModel(
            secrets: raceSecrets, transport: racing, listener: FakeListener(answer: .code("auth-code-1")))
        let raceFlow = Task { await raceModel.signInWithBrowser(for: "openrouter") }
        try await waitFor { racing.posts.count == 1 }
        _ = await raceModel.saveAPIKey("sk-or-v1-typed-0003", for: "openrouter")
        hold.release()
        let raced = await raceFlow.value
        XCTAssertFalse(raced)
        XCTAssertEqual(try raceSecrets.secret(for: "openrouter"), "sk-or-v1-typed-0003")
        XCTAssertFalse(
            racing.gets.contains { $0.authorization == .bearer("sk-or-v1-issued-0001") },
            "the issued key is never stored or checked")
    }

    private func waitFor(_ predicate: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !predicate(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(predicate(), "timed out")
    }

    func testAListenerOrBrowserThatDoesNotStartEndsTheFlow() async throws {
        let unstarted = await makeModel(
            secrets: InMemorySecretStore(), transport: SignInTransport(), listener: nil)
        let noListener = await unstarted.signInWithBrowser(for: "openrouter")
        XCTAssertFalse(noListener)
        XCTAssertTrue(opened.isEmpty, "no listener, no browser")
        XCTAssertEqual(
            unstarted.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung konnte nicht gestartet werden.")

        let listener = FakeListener(answer: nil)
        let unopened = await makeModel(
            secrets: InMemorySecretStore(), transport: SignInTransport(), listener: listener, opens: false)
        let noBrowser = await unopened.signInWithBrowser(for: "openrouter")
        XCTAssertFalse(noBrowser)
        XCTAssertEqual(listener.cancelCount, 1, "the listener closes when the browser does not open")
        XCTAssertTrue(unopened.browserSigningIn.isEmpty)
    }

    /// Only OpenRouter's catalog row signs in through the browser: a
    /// further instance enters its key by hand, and no other row has a flow.
    func testOnlyTheOpenRouterCatalogRowOffersTheBrowserSignIn() async {
        let model = await makeModel(
            secrets: InMemorySecretStore(), transport: SignInTransport(), listener: FakeListener(answer: nil))
        XCTAssertFalse(model.canSignInWithBrowser("openrouter@2"))
        let started = await model.signInWithBrowser(for: "openrouter@2")
        XCTAssertFalse(started)
        for descriptor in UsageAccountCatalog.all where descriptor.id != "openrouter" {
            XCTAssertFalse(model.canSignInWithBrowser(descriptor.id), descriptor.id)
        }
        XCTAssertTrue(opened.isEmpty)
    }

    /// "Abbrechen" ends the flow in every window, not only while the
    /// browser waits: while the listener starts, no browser opens; during
    /// the exchange, the issued key is never stored or checked.
    func testCancelWhileTheListenerStartsOrTheExchangeRunsStoresNothing() async throws {
        let starting = ExchangeHold()
        let listener = FakeListener(answer: .code("auth-code-1"))
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let model = await makeModel(
            secrets: secrets, transport: transport, listener: listener,
            startListener: { state in
                await starting.wait()
                return listener.start(state)
            })
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { starting.isWaiting }
        model.cancelBrowserSignIn("openrouter")
        starting.release()
        let started = await flow.value
        XCTAssertFalse(started)
        XCTAssertTrue(opened.isEmpty, "a cancelled flow opens no browser")
        XCTAssertEqual(listener.cancelCount, 1, "the late listener closes")
        XCTAssertTrue(transport.posts.isEmpty)
        XCTAssertEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)

        opened = []
        let hold = ExchangeHold()
        let exchanging = SignInTransport(holdExchange: hold)
        let exchangeSecrets = InMemorySecretStore()
        let exchangeModel = await makeModel(
            secrets: exchangeSecrets, transport: exchanging, listener: FakeListener(answer: .code("auth-code-1")))
        let exchangeFlow = Task { await exchangeModel.signInWithBrowser(for: "openrouter") }
        try await waitFor { exchanging.posts.count == 1 }
        exchangeModel.cancelBrowserSignIn("openrouter")
        hold.release()
        let exchanged = await exchangeFlow.value
        XCTAssertFalse(exchanged)
        XCTAssertNil(try exchangeSecrets.secret(for: "openrouter"))
        XCTAssertTrue(exchanging.gets.isEmpty, "the issued key is never checked")
        XCTAssertEqual(
            exchangeModel.actionMessage(for: "openrouter"),
            "OpenRouter: Anmeldung abgebrochen. OpenRouter hat bereits einen Schlüssel ausgegeben, "
                + "AISM hat ihn nicht gespeichert.")
        XCTAssertTrue(exchangeModel.browserSigningIn.isEmpty)
    }

    /// A cancel after the listener took the code, before the flow resumes,
    /// sends no exchange: the listener no longer reacts to it.
    func testCancelAfterTheCodeArrivedSendsNoExchange() async throws {
        let taken = ExchangeHold()
        let listener = FakeListener(answer: .code("auth-code-1"), holdAnswer: taken)
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let model = await makeModel(secrets: secrets, transport: transport, listener: listener)
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { taken.isWaiting }
        model.cancelBrowserSignIn("openrouter")
        taken.release()
        let stored = await flow.value
        XCTAssertFalse(stored)
        XCTAssertTrue(transport.posts.isEmpty, "no exchange after a cancel")
        XCTAssertNil(try secrets.secret(for: "openrouter"))
        XCTAssertEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)
    }

    /// A key typed and removed again during the exchange keeps the removal
    /// message: the typed key, not the user, ended the flow.
    func testATypedThenRemovedKeyKeepsItsMessage() async throws {
        let hold = ExchangeHold()
        let transport = SignInTransport(holdExchange: hold)
        let secrets = InMemorySecretStore()
        let model = await makeModel(
            secrets: secrets, transport: transport, listener: FakeListener(answer: .code("auth-code-1")))
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { transport.posts.count == 1 }
        _ = await model.saveAPIKey("sk-or-v1-typed-0005", for: "openrouter")
        model.removeAPIKey(for: "openrouter")
        hold.release()
        _ = await flow.value
        XCTAssertNil(try secrets.secret(for: "openrouter"))
        XCTAssertEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Schlüssel entfernt.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)
    }

    /// Network requests run only while a surface is open (ADR-021): closing
    /// the last one ends a pending browser sign-in before its exchange.
    func testClosingTheLastSurfaceEndsAPendingSignIn() async throws {
        let listener = FakeListener(answer: nil)
        let secrets = InMemorySecretStore()
        let transport = SignInTransport()
        let model = await makeModel(secrets: secrets, transport: transport, listener: listener)
        model.surfaceDidOpen()
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { !self.opened.isEmpty }
        model.surfaceDidClose()
        // Fails instead of hanging if the close no longer ends the flow.
        try await waitFor { listener.cancelCount == 1 }
        if listener.cancelCount == 0 { model.cancelBrowserSignIn("openrouter") }
        let stored = await flow.value
        XCTAssertFalse(stored)
        XCTAssertEqual(listener.cancelCount, 1)
        XCTAssertTrue(transport.posts.isEmpty)
        XCTAssertNil(try secrets.secret(for: "openrouter"))
        XCTAssertEqual(model.actionMessage(for: "openrouter"), "OpenRouter: Anmeldung abgebrochen.")
        XCTAssertTrue(model.browserSigningIn.isEmpty)
    }

    /// A failed exchange after a key was typed keeps the typed key's message.
    func testAFailedExchangeDoesNotOverwriteATypedKeyMessage() async throws {
        let hold = ExchangeHold()
        let transport = SignInTransport(exchangeStatus: 403, holdExchange: hold)
        let secrets = InMemorySecretStore()
        let model = await makeModel(
            secrets: secrets, transport: transport, listener: FakeListener(answer: .code("auth-code-1")))
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { transport.posts.count == 1 }
        _ = await model.saveAPIKey("sk-or-v1-typed-0004", for: "openrouter")
        let typedMessage = model.actionMessage(for: "openrouter")
        hold.release()
        _ = await flow.value
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-v1-typed-0004")
        XCTAssertEqual(model.actionMessage(for: "openrouter"), typedMessage)
        XCTAssertTrue(model.browserSigningIn.isEmpty)
    }

    /// A typed key that cannot be stored keeps its own message and leaves
    /// the pending browser sign-in running.
    func testATypedKeyThatCannotBeStoredLeavesThePendingSignIn() async throws {
        let listener = FakeListener(answer: nil)
        let secrets = InMemorySecretStore()
        let model = await makeModel(secrets: secrets, transport: SignInTransport(), listener: listener)
        let flow = Task { await model.signInWithBrowser(for: "openrouter") }
        try await waitFor { !self.opened.isEmpty }
        let saved = await model.saveAPIKey("   ", for: "openrouter")
        XCTAssertFalse(saved)
        XCTAssertEqual(listener.cancelCount, 0)
        XCTAssertEqual(
            model.actionMessage(for: "openrouter"), "OpenRouter: Schlüssel ungültig oder nicht speicherbar.")
        XCTAssertTrue(model.browserSigningIn.contains("openrouter"))
        model.cancelBrowserSignIn("openrouter")
        _ = await flow.value
    }
}
