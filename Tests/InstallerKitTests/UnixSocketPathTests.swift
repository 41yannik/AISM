import XCTest
@testable import InstallerKit

final class UnixSocketPathTests: XCTestCase {

    func testFitsBoundaryAt103And104Bytes() {
        let fits = String(repeating: "a", count: 103)
        let tooLong = String(repeating: "a", count: 104)
        XCTAssertTrue(UnixSocketPath.fits(fits))
        XCTAssertFalse(UnixSocketPath.fits(tooLong))
        XCTAssertEqual(
            MemoryLayout.size(ofValue: sockaddr_un().sun_path),
            104)
    }
}
