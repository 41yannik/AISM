import AccountKit
@testable import AppCore
import DomainCore
import Foundation
import XCTest

/// Records every request so a test sees exactly what left the model; the
/// balance answer is accepted so a verified key fetches once.
private final class RecordingTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(url: URL, secret: String)] = []

    var requests: [(url: URL, secret: String)] { lock.withLock { log } }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        lock.withLock { log.append((url, bearerToken)) }
        let body =
            #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"3.00","granted_balance":"0.00","topped_up_balance":"3.00"}]}"#
        return (200, Data(body.utf8))
    }

    func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {
        lock.withLock { log.append((url, "")) }
        return (404, Data())
    }
}

/// The key-page route of the browser-first sign-in (ADR-021 amendment
/// 2026-10-24, route c): "Anmelden" of an account without a CLI or OAuth
/// sign-in opens exactly the catalog's official key page through the
/// injected opener, keeps the settings for the paste, and the pasted key is
/// stored like a typed one and sent only to a documented quota source.
@MainActor
final class KeyPageSignInTests: XCTestCase {
    private var opened: [URL] = []
    private var yields = 0
    private var hides = 0

    private func makeModel(
        secrets: InMemorySecretStore = InMemorySecretStore(), transport: RecordingTransport = RecordingTransport(),
        opens: Bool = true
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
                openSignInPage: { url in
                    self.opened.append(url)
                    return opens
                },
                yieldActivation: { self.yields += 1 },
                hideSettings: { self.hides += 1 }))
        await model.performRefresh(force: true)
        return model
    }

    private func stored(_ secrets: InMemorySecretStore, _ item: String) -> String? {
        if case .value(let value) = secrets.read(item, policy: .noninteractive) { return value }
        return nil
    }

    func testAnmeldenOpensExactlyTheCatalogPageAndKeepsTheSettingsForThePaste() async throws {
        let secrets = InMemorySecretStore()
        let transport = RecordingTransport()
        let model = await makeModel(secrets: secrets, transport: transport)
        for id in ["deepseek", "zai"] {
            let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: id))
            guard case .apiKeyPage(let page, let kind) = descriptor.signInCapability else {
                return XCTFail("\(id) is a key-page account")
            }
            XCTAssertEqual(model.account(id: id)?.signIn, .signedOut, id)
            XCTAssertTrue(model.canSignInWithKeyPage(id), id)
            opened = []
            XCTAssertTrue(model.startKeyPageSignIn(id), id)
            XCTAssertEqual(opened, [page], "\(id): the catalog page and nothing else")
            XCTAssertEqual(opened.first?.scheme, "https", id)
            XCTAssertEqual(
                model.actionMessage(for: id),
                AccountsModel.keyPageSignInMessage(name: descriptor.displayName, kind: kind), id)
            if id == "zai" {
                XCTAssertEqual(kind, .guide)
                XCTAssertEqual(
                    model.actionMessage(for: id),
                    "Z.ai (GLM): Die Anleitung nennt, wo der Schlüssel entsteht. Ihn dort erstellen und hier einfügen.")
            }
            XCTAssertNil(stored(secrets, AccountsModel.keyItem(descriptor)), "\(id): opening a page stores nothing")
            XCTAssertEqual(model.account(id: id)?.signIn, .signedOut, "\(id): no state is claimed")
        }
        XCTAssertEqual(yields, 2, "the browser page gets the foreground")
        XCTAssertEqual(hides, 0, "the settings stay for the paste")
        XCTAssertTrue(transport.requests.isEmpty, "opening a page requests nothing")
        XCTAssertTrue(model.signingIn.isEmpty && model.browserSigningIn.isEmpty, "nothing is pending")
    }

    func testAFailedBrowserOpenSaysSoAndStoresNothing() async throws {
        let secrets = InMemorySecretStore()
        let model = await makeModel(secrets: secrets, opens: false)
        XCTAssertFalse(model.startKeyPageSignIn("zai"))
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(model.actionMessage(for: "zai"), "Z.ai (GLM): Browser konnte nicht geöffnet werden.")
        XCTAssertNil(stored(secrets, "zai"))
        XCTAssertEqual(model.account(id: "zai")?.signIn, .signedOut)
    }

    func testTheRouteIsOnlyForKeyPageAccounts() async {
        let model = await makeModel()
        for id in ["claude", "qwen", "openrouter", "kimi"] {
            XCTAssertFalse(model.canSignInWithKeyPage(id), id)
            XCTAssertFalse(model.startKeyPageSignIn(id), id)
        }
        XCTAssertFalse(model.startKeyPageSignIn("cursor"), "no catalog row")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(yields, 0)
    }

    /// The pasted key goes into the account's Keychain item and is sent
    /// once to the row's documented balance endpoint, or nowhere when the
    /// row has none ("kein Kontingent"); no message repeats the key.
    func testAPastedKeyIsStoredAndSentOnlyToADocumentedQuotaSource() async throws {
        let secrets = InMemorySecretStore()
        let transport = RecordingTransport()
        let model = await makeModel(secrets: secrets, transport: transport)
        model.startKeyPageSignIn("zai")

        let zaiSaved = await model.saveAPIKey("sk-zai-pasted-0001", for: "zai")
        XCTAssertTrue(zaiSaved)
        XCTAssertEqual(stored(secrets, "zai"), "sk-zai-pasted-0001")
        XCTAssertTrue(transport.requests.isEmpty, "a storedOnly key is never sent")
        XCTAssertEqual(model.account(id: "zai")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "zai")?.quota, .notProvided, "the provider exposes no quota")
        XCTAssertEqual(model.actionMessage(for: "zai"), "Z.ai (GLM): Schlüssel gespeichert.")

        model.startKeyPageSignIn("deepseek")
        let deepSeekSaved = await model.saveAPIKey("sk-ds-pasted-0002", for: "deepseek")
        XCTAssertTrue(deepSeekSaved)
        XCTAssertEqual(stored(secrets, "deepseek"), "sk-ds-pasted-0002")
        XCTAssertEqual(transport.requests.map(\.url.host), ["api.deepseek.com"], "one documented balance request")
        XCTAssertEqual(transport.requests.map(\.secret), ["sk-ds-pasted-0002"])
        XCTAssertEqual(model.account(id: "deepseek")?.signIn, .keyStored)
        for id in ["zai", "deepseek"] {
            let message = try XCTUnwrap(model.actionMessage(for: id))
            XCTAssertFalse(message.contains("pasted"), "\(id): the key never appears in a message")
        }
        // A stored key does not take the route away: a new key may be made.
        XCTAssertTrue(model.canSignInWithKeyPage("zai"))
    }
}
