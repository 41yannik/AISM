import XCTest
import AdapterCore
@testable import AccessibilityKit

/// The Window-menu rule the VS Code activation path applies. A picked window
/// must be pressed by its own exact title or not at all.
final class WindowMenuMatchingTests: XCTestCase {

    private let pair = [
        "a.swift — AISM — Visual Studio Code",
        "b.swift — AISM — Visual Studio Code",
    ]

    func testPickInASameNamePairMatchesOnlyThePickedWindow() {
        XCTAssertEqual(
            WindowMenuMatching.select(
                itemTitles: pair, wanted: pair[0]), 0)
        XCTAssertEqual(
            WindowMenuMatching.select(
                itemTitles: pair, wanted: pair[1]), 1)
    }

    /// Why the pick needs the exact rule: with the folder-name fallback the
    /// sibling matches too, and two matches refuse, so the chooser could not
    /// activate either window.
    func testFolderNameFallbackCannotActivateAPairAtAll() {
        let projectName = HostAdapters.electronProjectName(from: pair[0])
        XCTAssertTrue(
            pair.allSatisfy {
                WindowMenuMatching.matches(itemTitle: $0, wanted: pair[0], projectName: projectName)
            })
    }

    /// The picked window changed its title since the scan. The sibling of the
    /// same project must never be pressed in its place.
    func testRetitledPickIsRefusedAndTheSiblingIsNeverPressed() {
        let now = [
            "a.swift — Other — Visual Studio Code",
            "b.swift — AISM — Visual Studio Code",
        ]
        let wanted = "a.swift — AISM — Visual Studio Code"
        XCTAssertNil(
            WindowMenuMatching.select(
                itemTitles: now, wanted: wanted))
        // The ordinary folder-name walk would press b here, which is exactly
        // what a pick must not do.
        let projectName = HostAdapters.electronProjectName(from: wanted)
        XCTAssertEqual(
            now.indices.filter {
                WindowMenuMatching.matches(itemTitle: now[$0], wanted: wanted, projectName: projectName)
            }, [1])
    }

    func testIdenticalTitlesRefuse() {
        XCTAssertNil(
            WindowMenuMatching.select(
                itemTitles: [pair[0], pair[0]], wanted: pair[0]))
    }

    func testMatcherIgnoresTheFolderNameWhenNoneIsGiven() {
        XCTAssertFalse(
            WindowMenuMatching.matches(
                itemTitle: pair[1], wanted: pair[0], projectName: nil))
        XCTAssertTrue(
            WindowMenuMatching.matches(
                itemTitle: pair[1], wanted: pair[0], projectName: "AISM"))
    }

    /// Duplicate-looking pair with one entry the walk could not read: the
    /// unreadable one might be the picked window, so the readable sibling
    /// must not be pressed as the "only" match.
    func testUnreadableEntryRefusesTheExactPick() {
        let wanted = pair[0]
        XCTAssertNil(
            WindowMenuMatching.select(
                itemTitles: [nil, pair[1]], wanted: wanted))
        XCTAssertNil(
            WindowMenuMatching.select(
                itemTitles: [wanted, nil], wanted: wanted),
            "even a visible exact match refuses while another entry is unreadable")
    }

    func testWindowMenuIsIdentifiedByItsTitleOnly() {
        XCTAssertTrue(WindowMenuMatching.windowMenuTitles.contains("Window"))
        XCTAssertTrue(WindowMenuMatching.windowMenuTitles.contains("Fenster"))
        XCTAssertFalse(WindowMenuMatching.windowMenuTitles.contains("File"))
    }

    // MARK: Why nothing was pressed (A7)

    /// Two items with the picked window's exact title are a proven duplicate,
    /// even when a third entry is unreadable. The controller then names the
    /// duplicate instead of offering a retry that presses nothing again.
    func testDuplicateExactTitlesInThePickAreAmbiguousNotRefused() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [wanted, wanted], wanted: wanted), .failure(.ambiguousWindow))
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [wanted, nil, wanted], wanted: wanted), .failure(.ambiguousWindow))
    }

    func testAMissingOrUnreadablePickIsNoValue() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [], wanted: wanted), .failure(.noValue))
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [pair[1]], wanted: wanted), .failure(.noValue))
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [nil, wanted], wanted: wanted), .failure(.noValue))
        XCTAssertEqual(
            WindowMenuMatching.exactSelection(
                itemTitles: [pair[1], wanted], wanted: wanted), .success(1))
    }

    /// The folder-name walk: only duplicates of the exact title are ambiguous.
    /// Two titles that share only the folder name stay "not found", because a
    /// manual pick by exact title can still tell them apart.
    func testOnlyExactDuplicatesMakeTheWalkAmbiguous() {
        let wanted = pair[0]
        XCTAssertNil(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [wanted], wanted: wanted))
        XCTAssertNil(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [pair[1]], wanted: wanted),
            "one folder-name match is still the one item to press")
        XCTAssertEqual(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [wanted, wanted], wanted: wanted), .ambiguousWindow)
        XCTAssertEqual(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [pair[1], "c.swift — AISM — Visual Studio Code"],
                wanted: wanted), .noValue)
        XCTAssertEqual(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [wanted, pair[1]], wanted: wanted), .noValue)
        XCTAssertEqual(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [], wanted: wanted), .noValue)
    }

    // MARK: Walk order (A7 rework R1)

    /// Models `AXClient.collectMenuItems` over a flat item list: it checks the
    /// stop rule before each item, collects every match, then decides.
    private func walk(_ items: [String], wanted: String) -> (refusal: AXFailure?, visited: Int) {
        var matched: [String] = []
        var visited = 0
        for item in items {
            if WindowMenuMatching.walkCanStop(matchedTitles: matched, wanted: wanted) { break }
            visited += 1
            if WindowMenuMatching.matches(itemTitle: item, wanted: wanted, projectName: "AISM") {
                matched.append(item)
            }
        }
        return (WindowMenuMatching.walkRefusal(matchedTitles: matched, wanted: wanted), visited)
    }

    /// Folder-name hits ahead of the exact items used to end the walk and
    /// hide the exact duplicate behind them.
    func testFolderHitsFirstDoNotHideAnExactDuplicate() {
        let wanted = pair[0]
        let folder = [pair[1], "c.swift — AISM — Visual Studio Code"]
        XCTAssertEqual(
            walk(folder + [wanted, wanted], wanted: wanted).refusal,
            .ambiguousWindow)
        XCTAssertEqual(
            walk(folder + [wanted], wanted: wanted).refusal, .noValue,
            "one exact item among folder hits keeps today's refusal")
        XCTAssertEqual(
            walk([wanted, pair[1], wanted], wanted: wanted).refusal,
            .ambiguousWindow, "the order of the items does not matter")
    }

    /// The walk stops as soon as two exact items prove the duplicate, and not
    /// before: folder-name hits alone never end it.
    func testTheWalkStopsOnlyOnAProvenExactDuplicate() {
        let wanted = pair[0]
        XCTAssertFalse(
            WindowMenuMatching.walkCanStop(
                matchedTitles: [pair[1], "c.swift — AISM — Visual Studio Code", wanted],
                wanted: wanted))
        XCTAssertTrue(
            WindowMenuMatching.walkCanStop(
                matchedTitles: [pair[1], wanted, wanted], wanted: wanted))
        XCTAssertEqual(walk([wanted, wanted, pair[1], "x"], wanted: wanted).visited, 2)
        XCTAssertNil(walk(["File", wanted, "Help"], wanted: wanted).refusal)
    }

    /// A walk that could not see every item never presses: an unread item
    /// could be the exact duplicate of the one match, or the exact item behind
    /// a folder-name match. Only a proven exact duplicate outranks that.
    func testAnIncompleteWalkPressesNothing() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [pair[1]], wanted: wanted, complete: false, deadlinePassed: false), .menuUnreadable,
            "incomplete with a folder-name match only")
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [], wanted: wanted, complete: false, deadlinePassed: false), .menuUnreadable)
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [wanted], wanted: wanted, complete: false, deadlinePassed: false), .menuUnreadable,
            "incomplete with one exact match")
        XCTAssertNil(
            WindowMenuMatching.walkDecision(
                matchedTitles: [wanted], wanted: wanted, complete: true, deadlinePassed: false),
            "complete with one exact match presses it")
        XCTAssertNil(
            WindowMenuMatching.walkDecision(
                matchedTitles: [pair[1]], wanted: wanted, complete: true, deadlinePassed: false),
            "complete with one folder-name match keeps today's press")
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [pair[1], wanted, wanted], wanted: wanted, complete: false, deadlinePassed: false),
            .ambiguousWindow, "a proven duplicate is the answer even on a partial walk")
    }

    /// Both paths decide in one order: a proven exact duplicate, then the
    /// deadline, then completeness. A late duplicate is still a duplicate; a
    /// late single match is a timeout, never a press.
    func testADuplicateOutranksTheDeadlineOnBothPaths() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [wanted, wanted], wanted: wanted,
                complete: false, deadlinePassed: true), .ambiguousWindow)
        XCTAssertEqual(
            WindowMenuMatching.walkDecision(
                matchedTitles: [wanted], wanted: wanted,
                complete: true, deadlinePassed: true), .timedOut)
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [wanted, nil, wanted], wanted: wanted,
                complete: false, deadlinePassed: true), .failure(.ambiguousWindow))
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [pair[1], wanted], wanted: wanted,
                complete: true, deadlinePassed: true), .failure(.timedOut))
    }

    /// The pick path without a deadline problem keeps `exactSelection`'s
    /// answers, and an incomplete walk without a proven duplicate refuses.
    func testThePickDecisionRefusesAnIncompleteWalkWithoutADuplicate() {
        let wanted = pair[0]
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [pair[1], wanted], wanted: wanted,
                complete: true, deadlinePassed: false), .success(1))
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [wanted], wanted: wanted,
                complete: false, deadlinePassed: false), .failure(.menuUnreadable))
        XCTAssertEqual(
            WindowMenuMatching.exactDecision(
                itemTitles: [wanted, wanted], wanted: wanted,
                complete: true, deadlinePassed: false), .failure(.ambiguousWindow))
    }

    /// The Window-menu route looks the title up through the token. No title
    /// is a stale binding; a title that no item carries stays `.noValue`,
    /// because the window may only have been retitled.
    func testAMissingRegisteredTitleIsAStaleBinding() {
        XCTAssertEqual(WindowMenuMatching.wantedTitle(nil), .failure(.staleBinding))
        XCTAssertEqual(WindowMenuMatching.wantedTitle(""), .failure(.staleBinding))
        XCTAssertEqual(WindowMenuMatching.wantedTitle(pair[0]), .success(pair[0]))
        XCTAssertEqual(
            WindowMenuMatching.walkRefusal(
                matchedTitles: [], wanted: pair[0]), .noValue)
    }
}
