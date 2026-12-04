import XCTest
import UIModel
@testable import AppCore

@MainActor
final class LoginStartModelTests: XCTestCase {

    final class FakeLoginItem: LoginItemControlling {
        var state: LoginStartState
        var error: Error?
        var received: [Bool] = []
        init(state: LoginStartState) { self.state = state }
        func currentState() -> LoginStartState { state }
        func setEnabled(_ on: Bool) throws {
            received.append(on)
            if let error { throw error }
            state = on ? .enabled : .disabled
        }
    }

    struct TestError: LocalizedError {
        var errorDescription: String? { "kaputt" }
    }

    func testInitReadsCurrentState() {
        let model = LoginStartModel(control: FakeLoginItem(state: .requiresApproval))
        XCTAssertEqual(model.state, .requiresApproval)
        XCTAssertNil(model.lastError)
    }

    func testEnableTransitionsToEnabled() {
        let fake = FakeLoginItem(state: .disabled)
        let model = LoginStartModel(control: fake)
        model.setEnabled(true)
        XCTAssertEqual(fake.received, [true])
        XCTAssertEqual(model.state, .enabled)
        XCTAssertNil(model.lastError)
    }

    func testDisableTransitionsToDisabled() {
        let model = LoginStartModel(control: FakeLoginItem(state: .enabled))
        model.setEnabled(false)
        XCTAssertEqual(model.state, .disabled)
    }

    func testBackingReportsRequiresApprovalAfterEnable() {
        // macOS registered the item but the user still has to approve it.
        let fake = FakeLoginItem(state: .disabled)
        let model = LoginStartModel(control: fake)
        model.setEnabled(true)
        fake.state = .requiresApproval  // system flips asynchronously
        model.refresh()
        XCTAssertEqual(model.state, .requiresApproval)
    }

    func testFailedToggleSurfacesErrorAndRefreshesState() {
        let fake = FakeLoginItem(state: .disabled)
        fake.error = TestError()
        let model = LoginStartModel(control: fake)
        model.setEnabled(true)
        XCTAssertEqual(model.state, .disabled)
        XCTAssertEqual(model.lastError, "Login-Start konnte nicht geändert werden: kaputt")
    }

    func testSuccessfulToggleClearsPreviousError() {
        let fake = FakeLoginItem(state: .disabled)
        fake.error = TestError()
        let model = LoginStartModel(control: fake)
        model.setEnabled(true)
        XCTAssertNotNil(model.lastError)
        fake.error = nil
        model.setEnabled(true)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.state, .enabled)
    }

    func testNotSupportedIsObservable() {
        let model = LoginStartModel(control: FakeLoginItem(state: .notSupported))
        XCTAssertEqual(model.state, .notSupported)
    }

    func testCompletingOnboardingWithTheToggleOffLeavesLoginStartOff() {
        let fake = FakeLoginItem(state: .disabled)
        let model = LoginStartModel(control: fake)

        model.onboardingDidComplete()

        XCTAssertEqual(fake.received, [], "completion must not register the login item")
        XCTAssertEqual(model.state, .disabled)
    }

    func testCompletingOnboardingPicksUpAChangeMadeOutsideTheModel() {
        let fake = FakeLoginItem(state: .disabled)
        let model = LoginStartModel(control: fake)
        fake.state = .requiresApproval

        model.onboardingDidComplete()

        XCTAssertEqual(fake.received, [])
        XCTAssertEqual(model.state, .requiresApproval)
    }
}
