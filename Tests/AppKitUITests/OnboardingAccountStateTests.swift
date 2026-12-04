import XCTest
import DomainCore
import InstallerKit
import UIModel
@testable import AppCore
@testable import AppKitUI

/// The "Deine Tools" page must show the sign-in state of the real accounts. The
/// defect this pins is the caller: the page used to pass `accounts: []`, which
/// made `.signedIn` unreachable. The view now takes an `AccountsModel` and the
/// page composes the projection from it.
@MainActor
final class OnboardingAccountStateTests: XCTestCase {

    func testTheViewCarriesTheAccountsModelItIsGiven() {
        let model = makeOfflineAccountsModel()
        let fixture = OnboardingFixture(step: .tools, accounts: model)
        XCTAssertTrue(
            fixture.view.accounts === model,
            "the tools page must read the injected accounts, not an empty model")
    }

    /// A connected account for an installed client must land in `.signedIn`,
    /// and must not also produce a duplicate catalog row.
    func testAConnectedAccountForAnInstalledClientIsSignedIn() async {
        let model = makeOfflineAccountsModel(
            executables: ["claude"],
            runStatus: { _, _ in
                (exitCode: 0, stdout: #"{"loggedIn":true,"subscriptionType":"max"}"#, stderr: "")
            })
        await model.performRefresh(force: true)
        XCTAssertFalse(model.accounts.isEmpty, "the fixture account must exist")

        let fixture = OnboardingFixture(step: .tools, accounts: model)
        let overview = OnboardingToolsProjection.overview(
            accounts: fixture.view.accounts.accounts,
            integrations: fixture.model.providerIntegrations)

        XCTAssertEqual(overview.rows.first { $0.id == "claude" }?.state, .signedIn)
        XCTAssertTrue(overview.detected.contains { $0.id == "claude" })
        XCTAssertFalse(
            overview.rows.contains { $0.id == "claude-code" },
            "the signed-in account row replaces the catalog row")
        let activeCatalogCount =
            AIProviderCatalog.all.count - UsageAccountCatalog.unsupported.count
        XCTAssertEqual(overview.rows.count, activeCatalogCount)
    }

    /// An unchecked accounts model must not change the page: the tools page
    /// then shows exactly one row per active catalog provider, from the integration
    /// evidence, and claims no sign-in. Every account starts unchecked, so this
    /// is what first run looks like.
    func testUncheckedAccountsLeaveExactlyTheCatalogRows() {
        let fixture = OnboardingFixture(step: .tools)
        let overview = OnboardingToolsProjection.overview(
            accounts: fixture.view.accounts.accounts,
            integrations: fixture.model.providerIntegrations)

        let activeCatalogCount =
            AIProviderCatalog.all.count - UsageAccountCatalog.unsupported.count
        XCTAssertEqual(overview.rows.count, activeCatalogCount)
        XCTAssertEqual(Set(overview.rows.map(\.id)).count, overview.rows.count, "one row per provider")
        XCTAssertFalse(overview.rows.contains { $0.state == .signedIn })
        XCTAssertEqual(overview.rows.first { $0.id == "claude-code" }?.state, .detected)
        XCTAssertEqual(overview.rows.first { $0.id == "cline" }?.state, .notInstalled)
    }

    /// The real refresh path is what produces `.signedOut` for the providers
    /// without a checkable sign-in. Those four rows must stay "Nicht
    /// installiert" on this Mac: nothing about their client was ever looked at,
    /// so the page may not call them found tools (rule 1).
    func testARefreshDoesNotTurnUncheckedProvidersIntoFoundTools() async {
        let model = makeOfflineAccountsModel()
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "deepseek")?.signIn, .signedOut,
            "the fixture must reach the state that caused the defect")

        let fixture = OnboardingFixture(step: .tools, accounts: model)
        let overview = OnboardingToolsProjection.overview(
            accounts: fixture.view.accounts.accounts,
            integrations: fixture.model.providerIntegrations)
        for id in ["cursor", "antigravity", "deepseek", "glm"] {
            XCTAssertEqual(overview.rows.first { $0.id == id }?.state, .notInstalled, id)
        }
        XCTAssertFalse(
            overview.detected.contains {
                ["cursor", "antigravity", "deepseek", "glm"]
                    .contains($0.id)
            }, "no signed-out provider without a check counts as found")
    }
}
