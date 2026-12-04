import XCTest
import AdapterCore
@testable import AccessibilityKit

/// The pure menu walks behind both Window-menu routes, driven by a synthetic
/// tree. Each node states what each read returns, so unreadable roles,
/// titles and child lists can be placed exactly where a real host fails.
final class MenuWalkTests: XCTestCase {

    private typealias Read = WindowMenuMatching.MenuRead

    private final class Node {
        let name: String
        let isItem: Read<Bool>
        let title: Read<String>
        let children: Read<[Node]>

        init(
            _ name: String, isItem: Read<Bool> = .value(true),
            title: Read<String>? = nil, children: Read<[Node]> = .absent
        ) {
            self.name = name
            self.isItem = isItem
            self.title = title ?? .value(name)
            self.children = children
        }

        static func menu(_ name: String, _ kids: [Node]) -> Node {
            Node(name, isItem: .value(false), title: .absent, children: .value(kids))
        }
    }

    private let pair = [
        "a.swift — AISM — Visual Studio Code",
        "b.swift — AISM — Visual Studio Code",
    ]

    private func reads(
        deadlinePassed: @escaping () -> Bool = { false },
        visited: ((Node) -> Void)? = nil
    ) -> WindowMenuMatching.MenuReads<Node> {
        WindowMenuMatching.MenuReads(
            isMenuItem: { node in
                visited?(node); return node.isItem
            },
            title: { $0.title },
            children: { $0.children },
            deadlinePassed: deadlinePassed)
    }

    private func folderWalk(
        _ root: Node, wanted: String, reads: WindowMenuMatching.MenuReads<Node>? = nil
    ) -> (titles: [String], complete: Bool) {
        let walk = WindowMenuMatching.collectFolderMatches(
            below: root, wanted: wanted, projectName: "AISM", reads: reads ?? self.reads())
        return (walk.matches.map(\.title), walk.complete)
    }

    private func exactWalk(
        _ root: Node, reads: WindowMenuMatching.MenuReads<Node>? = nil
    ) -> (titles: [String?], complete: Bool) {
        let walk = WindowMenuMatching.collectExactEntries(
            below: root, reads: reads ?? self.reads())
        return (walk.entries.map(\.title), walk.complete)
    }

    /// The folder walk's whole verdict, as AXClient computes it.
    private func folderVerdict(_ root: Node, wanted: String) -> AXFailure? {
        let walk = folderWalk(root, wanted: wanted)
        return WindowMenuMatching.walkDecision(
            matchedTitles: walk.titles, wanted: wanted,
            complete: walk.complete, deadlinePassed: false)
    }

    private func exactVerdict(_ root: Node, wanted: String) -> Result<Int, AXFailure> {
        let walk = exactWalk(root)
        return WindowMenuMatching.exactDecision(
            itemTitles: walk.titles, wanted: wanted,
            complete: walk.complete, deadlinePassed: false)
    }

    /// The acceptance rule of both routes: a press happens only when the walk
    /// read everything it had to and exactly one item qualifies. Any hidden
    /// item, any second exact item, or no item at all refuses.
    func testNothingIsPressedUnlessTheWalkIsCompleteAndProvesOneTarget() {
        let wanted = pair[0]
        let one = Node.menu("Window", [Node("Minimize"), Node(wanted)])
        XCTAssertNil(folderVerdict(one, wanted: wanted))
        XCTAssertEqual(exactVerdict(one, wanted: wanted), .success(1))

        let hidden = Node.menu(
            "Window",
            [
                Node(wanted), Node("?", title: .unreadable),
            ])
        XCTAssertEqual(folderVerdict(hidden, wanted: wanted), .menuUnreadable)
        XCTAssertEqual(exactVerdict(hidden, wanted: wanted), .failure(.menuUnreadable))

        let twice = Node.menu("Window", [Node(wanted), Node(wanted)])
        XCTAssertEqual(folderVerdict(twice, wanted: wanted), .ambiguousWindow)
        XCTAssertEqual(exactVerdict(twice, wanted: wanted), .failure(.ambiguousWindow))

        let none = Node.menu("Window", [Node("Minimize")])
        XCTAssertEqual(folderVerdict(none, wanted: wanted), .noValue)
        XCTAssertEqual(exactVerdict(none, wanted: wanted), .failure(.noValue))
    }

    /// A matched folder-name item is not a leaf: its submenu is walked, so an
    /// exact duplicate below it is found and an unreadable item below it
    /// keeps the walk from pressing.
    func testAMatchedItemsSubmenuIsWalked() {
        let wanted = pair[0]
        let duplicateBelow = Node.menu(
            "Bar",
            [
                Node(pair[1], children: .value([Node(wanted), Node(wanted)]))
            ])
        XCTAssertEqual(folderVerdict(duplicateBelow, wanted: wanted), .ambiguousWindow)

        let unreadableBelow = Node.menu(
            "Bar",
            [
                Node(pair[1], children: .value([Node("?", title: .unreadable)]))
            ])
        let walk = folderWalk(unreadableBelow, wanted: wanted)
        XCTAssertEqual(walk.titles, [pair[1]])
        XCTAssertFalse(walk.complete)
        XCTAssertEqual(folderVerdict(unreadableBelow, wanted: wanted), .menuUnreadable)
    }

    /// An unreadable role costs that element's own check, not its subtree:
    /// both walks still descend and find what lies below.
    func testAnUnreadableRoleStillDescends() {
        let wanted = pair[0]
        let root = Node.menu(
            "Bar",
            [
                Node("?", isItem: .unreadable, children: .value([Node(wanted)]))
            ])
        let folder = folderWalk(root, wanted: wanted)
        XCTAssertEqual(folder.titles, [wanted])
        XCTAssertFalse(folder.complete)
        let exact = exactWalk(root)
        XCTAssertEqual(exact.titles, [wanted])
        XCTAssertFalse(exact.complete)
    }

    /// An exact duplicate below an element with an unreadable role is still
    /// a proven duplicate on the pick path.
    func testAnUnreadableParentDoesNotHideAnExactDuplicate() {
        let wanted = pair[0]
        let root = Node.menu(
            "Window",
            [
                Node("?", isItem: .unreadable, children: .value([Node(wanted), Node(wanted)]))
            ])
        XCTAssertEqual(exactVerdict(root, wanted: wanted), .failure(.ambiguousWindow))
    }

    /// An unreadable title marks the walk incomplete and still descends; on
    /// the pick path the item is an entry without a title.
    func testAnUnreadableTitleDescendsAndMarksTheWalkIncomplete() {
        let wanted = pair[0]
        let root = Node.menu(
            "Bar",
            [
                Node("?", title: .unreadable, children: .value([Node(wanted)]))
            ])
        let folder = folderWalk(root, wanted: wanted)
        XCTAssertEqual(folder.titles, [wanted])
        XCTAssertFalse(folder.complete)
        let exact = exactWalk(root)
        XCTAssertEqual(exact.titles, [nil, wanted])
        XCTAssertFalse(exact.complete)
    }

    /// An absent title is an answer, not a gap: the walk stays complete.
    func testAnAbsentTitleKeepsTheWalkComplete() {
        let wanted = pair[0]
        let root = Node.menu("Bar", [Node("separator", title: .absent), Node(wanted)])
        let folder = folderWalk(root, wanted: wanted)
        XCTAssertEqual(folder.titles, [wanted])
        XCTAssertTrue(folder.complete)
        let exact = exactWalk(root)
        XCTAssertEqual(exact.titles, [nil, wanted])
        XCTAssertTrue(exact.complete)
    }

    /// An unreadable child list ends that subtree and marks the walk
    /// incomplete; an absent one is a leaf.
    func testUnreadableChildrenEndTheSubtreeAndMarkTheWalkIncomplete() {
        let wanted = pair[0]
        let root = Node.menu(
            "Bar",
            [
                Node("Folder", children: .unreadable), Node(wanted),
            ])
        let folder = folderWalk(root, wanted: wanted)
        XCTAssertEqual(folder.titles, [wanted])
        XCTAssertFalse(folder.complete)
        XCTAssertFalse(exactWalk(root).complete)
        XCTAssertTrue(exactWalk(Node.menu("Bar", [Node(wanted)])).complete)
    }

    /// Nothing below the depth limit is read, and that limit marks the walk
    /// incomplete instead of passing for an empty menu.
    func testTheDepthLimitMarksTheWalkIncomplete() {
        let wanted = pair[0]
        var node = Node(wanted)
        for level in 0..<WindowMenuMatching.maxMenuDepth {
            node = Node.menu("L\(level)", [node])
        }
        XCTAssertTrue(folderWalk(node, wanted: wanted).complete)
        XCTAssertEqual(folderWalk(node, wanted: wanted).titles, [wanted])
        let deeper = Node.menu("Top", [node])
        let walk = folderWalk(deeper, wanted: wanted)
        XCTAssertEqual(walk.titles, [])
        XCTAssertFalse(walk.complete)
        XCTAssertFalse(exactWalk(deeper).complete)
    }

    /// A proven exact duplicate ends the folder walk without marking it
    /// incomplete, and nothing after it is read.
    func testTheFolderWalkStopsOnAProvenDuplicate() {
        let wanted = pair[0]
        var seen: [String] = []
        let root = Node.menu("Bar", [Node(wanted), Node(wanted), Node("after")])
        let walk = folderWalk(root, wanted: wanted, reads: reads(visited: { seen.append($0.name) }))
        XCTAssertEqual(walk.titles, [wanted, wanted])
        XCTAssertTrue(walk.complete)
        XCTAssertFalse(seen.contains("after"))
    }

    /// The deadline passing mid-walk stops the walk, marks it incomplete and
    /// ends as `.timedOut` on both paths, never as a press of what was found.
    func testADeadlineThatPassesMidWalkTimesOutOnBothPaths() {
        let wanted = pair[0]
        let root = Node.menu("Window", [Node(wanted), Node("later"), Node("last")])
        var reads = 0
        let deadline = { () -> Bool in
            reads += 1; return reads > 2
        }
        let folder = folderWalk(root, wanted: wanted, reads: self.reads(deadlinePassed: deadline))
        XCTAssertEqual(folder.titles, [wanted])
        XCTAssertFalse(folder.complete)
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: folder.titles, wanted: wanted,
                complete: folder.complete, deadlinePassed: true), .timedOut)

        reads = 0
        let exact = exactWalk(root, reads: self.reads(deadlinePassed: deadline))
        XCTAssertEqual(exact.titles, [wanted])
        XCTAssertFalse(exact.complete)
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: exact.titles, wanted: wanted,
                complete: exact.complete, deadlinePassed: true), .failure(.timedOut))
    }

    /// An incomplete walk past the deadline is a timeout, not an unreadable
    /// menu: the time limit is the cause the user can act on.
    func testAnIncompleteLateWalkIsATimeoutOnBothPaths() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [wanted], wanted: wanted,
                complete: false, deadlinePassed: true), .timedOut)
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [wanted], wanted: wanted,
                complete: false, deadlinePassed: true), .failure(.timedOut))
    }
}
