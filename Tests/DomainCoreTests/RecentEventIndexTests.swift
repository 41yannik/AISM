import XCTest
@testable import DomainCore

/// The index replaced a plain array whose `contains` ran on every event. These
/// tests pin the two things that change must NOT break: the persisted shape,
/// and FIFO semantics.
final class RecentEventIndexTests: XCTestCase {

    func testMembershipMatchesInsertion() {
        var index = RecentEventIndex()

        XCTAssertFalse(index.contains("a"))
        XCTAssertTrue(index.insert("a", limit: 4))
        XCTAssertTrue(index.contains("a"))
    }

    /// The reducer relies on this to skip the second copy of an event.
    func testInsertingTwiceReportsTheDuplicate() {
        var index = RecentEventIndex()

        XCTAssertTrue(index.insert("a", limit: 4))
        XCTAssertFalse(index.insert("a", limit: 4))
        XCTAssertEqual(index.count, 1)
    }

    func testEvictionDropsTheOldestFirst() {
        var index = RecentEventIndex()
        for id in ["a", "b", "c", "d", "e"] { index.insert(id, limit: 3) }

        XCTAssertEqual(Array(index), ["c", "d", "e"])
        XCTAssertFalse(index.contains("a"), "an evicted ID must not stay in the mirror")
        XCTAssertFalse(index.contains("b"))
        XCTAssertTrue(index.contains("c"))
    }

    /// Eviction moves a head pointer rather than shifting the array, so this
    /// asserts the compaction actually keeps memory bounded over a long run.
    func testLongRunStaysBounded() {
        var index = RecentEventIndex()
        for i in 0..<10_000 { index.insert("e\(i)", limit: 512) }

        XCTAssertEqual(index.count, 512)
        XCTAssertEqual(index.first, "e9488")
        XCTAssertEqual(index.last, "e9999")
        XCTAssertTrue(index.contains("e9999"))
        XCTAssertFalse(index.contains("e0"))
    }

    // MARK: The persisted shape must not have changed

    func testEncodesAsAPlainArrayOfStrings() throws {
        var index = RecentEventIndex()
        for id in ["a", "b"] { index.insert(id, limit: 8) }

        let data = try JSONEncoder().encode(index)

        XCTAssertEqual(String(data: data, encoding: .utf8), #"["a","b"]"#)
    }

    func testEncodingOmitsEvictedEntries() throws {
        var index = RecentEventIndex()
        for id in ["a", "b", "c"] { index.insert(id, limit: 2) }

        let data = try JSONEncoder().encode(index)

        XCTAssertEqual(String(data: data, encoding: .utf8), #"["b","c"]"#)
    }

    func testDecodesFromAPlainArrayAndIsQueryable() throws {
        let index = try JSONDecoder().decode(
            RecentEventIndex.self, from: Data(#"["x","y"]"#.utf8))

        XCTAssertEqual(Array(index), ["x", "y"])
        XCTAssertTrue(index.contains("y"), "a decoded index must have its mirror")
    }

    func testRoundTripsThroughMonitorState() throws {
        var state = MonitorState.empty
        state.recentEventIDs.insert("e1", limit: MonitorState.maxRecentEventIDs)
        let data = try JSONEncoder().encode(state)

        let decoded = try JSONDecoder().decode(MonitorState.self, from: data)

        XCTAssertTrue(decoded.recentEventIDs.contains("e1"))
        XCTAssertEqual(decoded, state)
    }

    func testEqualityFollowsContent() {
        var a = RecentEventIndex()
        a.insert("x", limit: 4)
        var b = RecentEventIndex()
        b.insert("x", limit: 4)

        XCTAssertEqual(a, b)
        b.insert("y", limit: 4)
        XCTAssertNotEqual(a, b)
    }

    /// An index built from an evicted state must compare equal to one built
    /// directly from the surviving IDs, or `MonitorState` equality would start
    /// depending on how the state was reached.
    func testEqualityIgnoresHowTheStateWasReached() {
        var evicted = RecentEventIndex()
        for id in ["a", "b", "c"] { evicted.insert(id, limit: 2) }

        XCTAssertEqual(evicted, RecentEventIndex(["b", "c"]))
    }
}
