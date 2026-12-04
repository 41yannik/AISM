import XCTest
@testable import AppCore

/// The screen-recording permission is the second one window navigation can
/// need, and the settings never mentioned it: a user only met it as a failure
/// toast after clicking a VS Code session.
@MainActor
final class ScreenRecordingSettingsModelTests: XCTestCase {

    func testStateIsReadAtInitialisation() {
        XCTAssertTrue(ScreenRecordingSettingsModel(preflight: { true }).isGranted)
        XCTAssertFalse(ScreenRecordingSettingsModel(preflight: { false }).isGranted)
    }

    func testRefreshReportsOnlyRealChanges() {
        var granted = false
        let model = ScreenRecordingSettingsModel(preflight: { granted })
        XCTAssertFalse(model.refresh(), "nothing moved")
        granted = true
        XCTAssertTrue(model.refresh(), "the grant has to be reported")
        XCTAssertTrue(model.isGranted)
        XCTAssertFalse(model.refresh(), "a second look at the same state is not a change")
    }

    /// It reports what the running process can do. macOS hands a newly granted
    /// permission only to a restarted process, so a model that cached the
    /// initial answer forever would keep claiming "nicht erteilt" after a
    /// restart, and one that never re-read would claim it before.
    func testRevocationIsPickedUpToo() {
        var granted = true
        let model = ScreenRecordingSettingsModel(preflight: { granted })
        XCTAssertTrue(model.isGranted)
        granted = false
        XCTAssertTrue(model.refresh())
        XCTAssertFalse(model.isGranted)
    }
}
