import XCTest
import ApplicationServices
import DomainCore
@testable import AccessibilityKit

final class AXClientContractTests: XCTestCase {
    func testScanDeadlineIsCompleteAtBoundaryAndTimesOutAfterward() {
        let deadline = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(AXClient.scanTimedOut(now: deadline, deadline: deadline))
        XCTAssertTrue(
            AXClient.scanTimedOut(
                now: deadline.addingTimeInterval(0.001),
                deadline: deadline
            )
        )
    }

    func testRegistryReturnsStableOpaqueTokenForSameElement() {
        let registry = AXWindowRegistry()
        let element = AXUIElementCreateApplication(getpid())
        let first = registry.token(for: element, pid: getpid())
        let second = registry.token(for: element, pid: getpid())

        XCTAssertEqual(first, second)
        XCTAssertFalse(first.rawValue.contains("window"))
        XCTAssertEqual(registry.count, 1)
    }

    func testRegistrySeparatesProcessesAndClearsReferences() {
        let registry = AXWindowRegistry()
        let element = AXUIElementCreateApplication(getpid())
        let first = registry.token(for: element, pid: getpid())
        let second = registry.token(for: element, pid: getpid() + 1)

        XCTAssertNotEqual(first, second)
        XCTAssertNil(registry.element(for: first, pid: getpid() + 1))
        XCTAssertNotNil(registry.element(for: first, pid: getpid()))
        registry.removeAll(for: getpid())
        XCTAssertNil(registry.element(for: first, pid: getpid()))
        XCTAssertEqual(registry.count, 1)
        registry.clear()
        XCTAssertEqual(registry.count, 0)
    }

    func testRegistryPrunesReferencesForHostsThatStopped() {
        let registry = AXWindowRegistry()
        let element = AXUIElementCreateApplication(getpid())
        let active = registry.token(for: element, pid: getpid())
        _ = registry.token(for: element, pid: getpid() + 1)

        registry.retainProcesses([getpid()])

        XCTAssertNotNil(registry.element(for: active, pid: getpid()))
        XCTAssertEqual(registry.count, 1)
    }
}
