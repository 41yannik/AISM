import XCTest
@testable import AdapterCore

final class NavigationActuationTests: XCTestCase {

    /// The channel's cancellation releases blocked work, which then asks
    /// `Task.isCancelled` to tell a cancel from a failure. The flag must
    /// already be set at that moment; otherwise a user's cancel read as a
    /// refused command (AppleScriptTerminalChannelTests failed 4 in 5 runs).
    func testTaskIsMarkedCancelledBeforeTheChannelIsReleased() {
        let task = Task<Result<NavigationEvidence, NavigationChannelFailure>, Never> {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return .failure(.cancelled)
        }
        let observed = ObservedFlag()
        let actuation = NavigationActuation(
            completion: task,
            cancellation: { observed.set(task.isCancelled) })

        actuation.cancel()

        XCTAssertEqual(observed.value, true)
    }

    private final class ObservedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool?
        func set(_ value: Bool) { lock.lock(); stored = value; lock.unlock() }
        var value: Bool? { lock.lock(); defer { lock.unlock() }; return stored }
    }
}
