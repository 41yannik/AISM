import XCTest
@testable import InstallerKit

final class CurrentExecutablePathTests: XCTestCase {
    func testCurrentProcessPathOutranksStaleLaunchArgument() {
        XCTAssertEqual(
            CurrentExecutablePath.resolve(
                processPath: "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor",
                argument0: "/old/location/AISessionMonitor.app/Contents/MacOS/AISessionMonitor"),
            "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor")
    }

    func testLaunchArgumentIsSafeFallbackWhenProcessLookupFails() {
        XCTAssertEqual(
            CurrentExecutablePath.resolve(processPath: nil, argument0: "/tmp/aism"),
            "/tmp/aism")
    }

    func testEmptyProcessPathUsesLaunchArgument() {
        XCTAssertEqual(
            CurrentExecutablePath.resolve(processPath: "", argument0: "/tmp/aism"),
            "/tmp/aism")
    }
}
