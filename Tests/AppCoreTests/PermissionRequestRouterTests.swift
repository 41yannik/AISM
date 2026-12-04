import XCTest
@testable import AppCore

@MainActor
final class PermissionRequestRouterTests: XCTestCase {
    func testFirstPressShowsThePromptLaterPressesOpenTheSettings() {
        let router = PermissionRequestRouter()
        XCTAssertEqual(router.route(isGranted: false), .systemPrompt)
        XCTAssertEqual(
            router.route(isGranted: false), .systemSettings,
            "macOS shows the prompt once; a second press must not be dead")
        XCTAssertEqual(router.route(isGranted: false), .systemSettings)
    }

    func testGrantedPermissionAlwaysOpensTheSettings() {
        let router = PermissionRequestRouter()
        XCTAssertEqual(router.route(isGranted: true), .systemSettings)
        XCTAssertEqual(
            router.route(isGranted: false), .systemPrompt,
            "a granted check does not use up the one prompt")
    }

    func testEachPermissionHasItsOwnPrompt() {
        let accessibility = PermissionRequestRouter()
        let screenRecording = PermissionRequestRouter()
        XCTAssertEqual(accessibility.route(isGranted: false), .systemPrompt)
        XCTAssertEqual(screenRecording.route(isGranted: false), .systemPrompt)
    }
}
