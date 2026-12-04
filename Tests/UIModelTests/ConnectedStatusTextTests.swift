import XCTest
import UIModel
import DomainCore

/// The connected-state wording is UI copy shared by the settings rows and the
/// usage overview: pinned byte for byte, and absent for every state that is
/// not connected or that carries a verified plan.
final class ConnectedStatusTextTests: XCTestCase {
    /// Owner decision 2026-10-06: says where the login was found and claims
    /// no check either way.
    func testCredentialFoundSaysTheLoginWasFoundLocally() {
        XCTAssertEqual(
            AccountSignInState.credentialFound.connectedStatusText,
            "Angemeldet (lokal erkannt)")
    }

    /// ADR-021 amendment 2026-10-09 (A1): a key that is only stored is
    /// named as unchecked.
    func testKeyStoredNamesTheStoredKeyAsUnchecked() {
        XCTAssertEqual(
            AccountSignInState.keyStored.connectedStatusText,
            "API-Schlüssel gespeichert, nicht geprüft")
    }

    func testSignedInWithoutPlanSaysSignedIn() {
        XCTAssertEqual(AccountSignInState.signedIn(plan: nil).connectedStatusText, "Angemeldet")
    }

    /// A verified plan has its own wording, so this text stays out of it.
    func testSignedInWithPlanHasNoText() {
        XCTAssertNil(AccountSignInState.signedIn(plan: "Max").connectedStatusText)
    }

    func testStatesThatAreNotConnectedHaveNoText() {
        let states: [AccountSignInState] = [
            .unknown, .signedOut, .clientMissing, .checkFailed,
            .legacyCredentialFound, .keyInaccessible, .notCheckable,
        ]
        for state in states {
            XCTAssertNil(state.connectedStatusText, "\(state)")
        }
    }
}
