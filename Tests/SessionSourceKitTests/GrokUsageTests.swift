import XCTest
@testable import SessionSourceKit

final class GrokUsageTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/fake/home")
    /// Before 2026-10-02 Grok had no measured usage evidence and was kept out
    /// of the usage channel. Its `turn_completed` totals are measured now
    /// (ADR-021 addendum), so the default registry exposes it as a
    /// `UsageReportingSource`.
    func testGrokUsageIsRegisteredBecauseItsTurnTotalsAreMeasured() throws {
        let sources = LocalSourceRegistry.default(
            fileSystem: FakeFileSystem().system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            home: home)
        let source = try XCTUnwrap(sources.first { $0.providerID == "grok" })

        XCTAssertNotNil(source as? any UsageReportingSource)
    }
}
