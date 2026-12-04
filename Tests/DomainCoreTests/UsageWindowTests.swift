import XCTest
import DomainCore

/// The window type is the one place subscription-limit figures enter the
/// product; its fail-closed constructor is the guarantee that no untrusted
/// figure ever reaches the display.
final class UsageWindowTests: XCTestCase {

    func testValidValuesPassThrough() {
        let window = UsageWindow(
            validatedPercent: 83.0, windowMinutes: 10_080,
            resetsAtEpochSeconds: 1_787_301_745)
        XCTAssertEqual(window?.usedPercent, 83.0)
        XCTAssertEqual(window?.windowMinutes, 10_080)
        XCTAssertEqual(window?.resetsAt, Date(timeIntervalSince1970: 1_787_301_745))
        XCTAssertEqual(window?.remainingPercent, 17.0)
    }

    func testBoundaryPercentagesAreAccepted() {
        XCTAssertEqual(UsageWindow(validatedPercent: 0, windowMinutes: 300)?.usedPercent, 0)
        XCTAssertEqual(UsageWindow(validatedPercent: 100, windowMinutes: 300)?.usedPercent, 100)
    }

    func testOutOfRangePercentIsDroppedWhole() {
        XCTAssertNil(
            UsageWindow(
                validatedPercent: 100.1, windowMinutes: 300,
                resetsAtEpochSeconds: 1_787_301_745))
        XCTAssertNil(UsageWindow(validatedPercent: -0.1, windowMinutes: 300))
        XCTAssertNil(UsageWindow(validatedPercent: .nan, windowMinutes: 300))
        XCTAssertNil(UsageWindow(validatedPercent: .infinity, windowMinutes: 300))
    }

    func testNonPositiveWindowLengthIsDroppedWhole() {
        XCTAssertNil(UsageWindow(validatedPercent: 10, windowMinutes: 0))
        XCTAssertNil(UsageWindow(validatedPercent: 10, windowMinutes: -300))
    }

    /// A missing or meaningless reset instant yields a window without one —
    /// never a fabricated date.
    func testAbsentOrNonPositiveResetYieldsNilDate() {
        XCTAssertNil(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300,
                resetsAtEpochSeconds: nil)?.resetsAt)
        XCTAssertNil(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300,
                resetsAtEpochSeconds: 0)?.resetsAt)
        XCTAssertNil(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300,
                resetsAtEpochSeconds: -1)?.resetsAt)
    }

    func testProviderDateInitializerPassesThroughWithoutManufacturingEpoch() {
        let reset = Date(timeIntervalSince1970: 1_787_301_745.5)
        let window = UsageWindow(
            validatedPercent: 37.5, windowMinutes: 10_080, resetsAt: reset)

        XCTAssertEqual(window?.remainingPercent, 62.5)
        XCTAssertEqual(window?.resetsAt, reset)
    }
}
