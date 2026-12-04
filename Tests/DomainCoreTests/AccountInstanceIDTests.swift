import XCTest
@testable import DomainCore

/// Account instances (ADR-021 A2, plan P8a): instance 1 is the bare catalog
/// id, every further instance is `<id>@<n>`.
final class AccountInstanceIDTests: XCTestCase {
    func testInstanceOneKeepsTheBareId() {
        let first = AccountInstanceID.first("claude")
        XCTAssertEqual(first.rawValue, "claude")
        XCTAssertTrue(first.isFirst)
        XCTAssertEqual(first.number, 1)
        for account in UsageAccountCatalog.all {
            XCTAssertEqual(AccountInstanceID.first(account.id).rawValue, account.id)
            XCTAssertEqual(
                AccountInstanceID.first(account.id),
                AccountInstanceID(provider: account.id, number: 1))
        }
    }

    func testFurtherInstancesAppendTheNumber() {
        let second = AccountInstanceID(provider: "claude", number: 2)
        XCTAssertEqual(second?.rawValue, "claude@2")
        XCTAssertEqual(AccountInstanceID(provider: "grok", number: 12)?.rawValue, "grok@12")
        XCTAssertFalse(second?.isFirst ?? true)
    }

    func testRawValueRoundTripsAndRejectsForeignShapes() {
        for raw in ["claude", "claude@2", "codex@10", "claude-code"] {
            XCTAssertEqual(AccountInstanceID(rawValue: raw)?.rawValue, raw, raw)
        }
        XCTAssertEqual(AccountInstanceID(rawValue: "claude")?.number, 1)
        XCTAssertEqual(AccountInstanceID(rawValue: "claude@2")?.number, 2)
        for raw in [
            "", "claude@1", "claude@0", "claude@-2", "claude@02", "claude@", "@2",
            "claude@2@3", "claude@x", "claude#key", "claude@2#admin",
        ] {
            XCTAssertNil(AccountInstanceID(rawValue: raw), raw)
        }
    }

    func testInvalidProvidersAndNumbersAreRefused() {
        XCTAssertNil(AccountInstanceID(provider: "", number: 1))
        XCTAssertNil(AccountInstanceID(provider: "claude@2", number: 1))
        XCTAssertNil(AccountInstanceID(provider: "claude#key", number: 1))
        XCTAssertNil(AccountInstanceID(provider: "claude", number: 0))
    }

    func testCodableRejectsInvalidInstances() throws {
        let decoder = JSONDecoder()
        let good = try decoder.decode(
            AccountInstanceID.self, from: Data(#"{"provider":"codex","number":3}"#.utf8))
        XCTAssertEqual(good.rawValue, "codex@3")
        XCTAssertThrowsError(
            try decoder.decode(
                AccountInstanceID.self, from: Data(#"{"provider":"codex","number":0}"#.utf8)))
        XCTAssertThrowsError(
            try decoder.decode(
                AccountInstanceID.self, from: Data(#"{"provider":"co@dex","number":2}"#.utf8)))
    }

    func testNoCatalogIdContainsTheReservedSeparators() {
        for account in UsageAccountCatalog.all {
            XCTAssertFalse(account.id.contains("@"), account.id)
            XCTAssertFalse(account.id.contains("#"), account.id)
        }
    }
}
