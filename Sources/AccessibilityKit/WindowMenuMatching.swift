import Foundation
import AdapterCore

/// Which Window-menu item stands for the target window. Pure, so the rule the
/// AX menu walk applies is testable without a live host.
enum WindowMenuMatching {

    /// An item matches on the exact window title, or, when `projectName` is
    /// given, on the same folder name. The folder-name fallback tolerates a
    /// title that changed since the scan; pass nil to forbid it (a window the
    /// user picked must be addressed by its own identity only).
    static func matches(itemTitle: String, wanted: String, projectName: String?) -> Bool {
        if itemTitle == wanted { return true }
        guard let projectName else { return false }
        return HostAdapters.electronProjectName(from: itemTitle) == projectName
    }

    /// Titles of the menu-bar item that holds the window list. VS Code
    /// localizes its menus; an unlisted language finds no Window menu and the
    /// exact pick refuses instead of searching every menu.
    static let windowMenuTitles: Set<String> = ["Window", "Fenster"]

    /// The index of the one item whose title is exactly `wanted`, or nil when
    /// none or more than one matches. This is the picked-window path: the
    /// folder-name fallback never applies, and ambiguity refuses instead of
    /// guessing. A nil entry is a menu item whose title could not be read; it
    /// might be the picked window, so the whole selection refuses rather than
    /// press a sibling that only looks like the sole match.
    static func select(itemTitles: [String?], wanted: String) -> Int? {
        try? exactSelection(itemTitles: itemTitles, wanted: wanted).get()
    }

    /// `select` with the reason it refused. Two or more items carrying the
    /// exact title are `.ambiguousWindow`, also when another entry is
    /// unreadable: the duplicate is proven either way, and a retry or a pick
    /// resolves through the same title. An unreadable entry without that
    /// proof, or no exact item at all, is `.noValue`.
    static func exactSelection(
        itemTitles: [String?], wanted: String
    ) -> Result<Int, AXFailure> {
        let hits = itemTitles.indices.filter {
            guard let title = itemTitles[$0] else { return false }
            return matches(itemTitle: title, wanted: wanted, projectName: nil)
        }
        if hits.count > 1 { return .failure(.ambiguousWindow) }
        if itemTitles.contains(where: { $0 == nil }) { return .failure(.noValue) }
        guard let index = hits.first else { return .failure(.noValue) }
        return .success(index)
    }

    /// Why the folder-name walk presses nothing, or nil when exactly one item
    /// matched. Only duplicates of the exact title are ambiguous: two items
    /// that match by folder name alone are different titles, which a manual
    /// pick (exact title, no fallback) can still tell apart.
    static func walkRefusal(matchedTitles: [String], wanted: String) -> AXFailure? {
        if matchedTitles.count == 1 { return nil }
        let exact = matchedTitles.filter { $0 == wanted }.count
        return exact > 1 ? .ambiguousWindow : .noValue
    }

    /// The pick path's verdict after its walk, in a fixed order. A proven
    /// exact duplicate is `.ambiguousWindow` first, also past the deadline:
    /// a timeout would offer a retry that must refuse again. Then a passed
    /// deadline is `.timedOut`, then an incomplete walk `.menuUnreadable`,
    /// then `exactSelection`.
    static func exactDecision(
        itemTitles: [String?], wanted: String, complete: Bool, deadlinePassed: Bool
    ) -> Result<Int, AXFailure> {
        if itemTitles.lazy.filter({ $0 == wanted }).prefix(2).count >= 2 {
            return .failure(.ambiguousWindow)
        }
        if deadlinePassed { return .failure(.timedOut) }
        guard complete else { return .failure(.menuUnreadable) }
        return exactSelection(itemTitles: itemTitles, wanted: wanted)
    }

    /// The folder-name walk's verdict, or nil to press the one match, in the
    /// same order as `exactDecision`. A proven exact duplicate is
    /// `.ambiguousWindow` whatever else the walk missed or however late it
    /// ran. Then a passed deadline is `.timedOut`. Otherwise a walk that could
    /// not see every item refuses as `.menuUnreadable`, even with a single exact
    /// match: an unread item could be its duplicate, and a folder-name match
    /// is never pressed on partial evidence.
    static func walkDecision(
        matchedTitles: [String], wanted: String, complete: Bool,
        deadlinePassed: Bool
    ) -> AXFailure? {
        if walkCanStop(matchedTitles: matchedTitles, wanted: wanted) {
            return .ambiguousWindow
        }
        if deadlinePassed { return .timedOut }
        guard complete else { return .menuUnreadable }
        return walkRefusal(matchedTitles: matchedTitles, wanted: wanted)
    }

    /// Whether the folder-name walk has seen enough. Only two exact-title
    /// items settle the outcome (`.ambiguousWindow`), so folder-name hits
    /// alone never end the walk early: an early stop on them made the answer
    /// depend on menu order and hid exact duplicates further down. Depth and
    /// deadline still bound the walk.
    static func walkCanStop(matchedTitles: [String], wanted: String) -> Bool {
        matchedTitles.lazy.filter { $0 == wanted }.prefix(2).count >= 2
    }

    /// The title the Window-menu route searches for. The route addresses the
    /// window by the title the registry remembers for the token; no title
    /// means the token no longer names a window this registry knows, which is
    /// a stale binding, not an empty menu.
    static func wantedTitle(_ registered: String?) -> Result<String, AXFailure> {
        guard let registered, !registered.isEmpty else {
            return .failure(.staleBinding)
        }
        return .success(registered)
    }

    // MARK: The menu walks, free of AX types

    /// One attribute read of one menu element. `absent` is a readable answer
    /// ("this element has no such attribute"); `unreadable` is a failed read.
    enum MenuRead<Value> {
        case value(Value)
        case absent
        case unreadable
    }

    /// The reads a walk needs. `isMenuItem` is the first read of every visited
    /// element, after the depth and deadline checks, so the caller can set its
    /// per-element messaging timeout there.
    struct MenuReads<Node> {
        var isMenuItem: (Node) -> MenuRead<Bool>
        var title: (Node) -> MenuRead<String>
        var children: (Node) -> MenuRead<[Node]>
        var deadlinePassed: () -> Bool
    }

    /// Elements below this depth are not visited; reaching it marks the walk
    /// incomplete.
    static let maxMenuDepth = 5

    /// The folder-name walk over the whole menu bar. `complete` turns false
    /// for anything it could not see: an unreadable or absent role, an
    /// unreadable title or child list, a subtree below the depth limit, or the
    /// deadline. An unreadable role or title costs only that element's own
    /// match check; the walk still descends into its children, which may
    /// prove an exact duplicate. A matched item's subtree is walked too, so a
    /// match there counts and an unreadable one marks the walk incomplete. An
    /// absent title is read, not unreadable: the item names no window. A
    /// proven exact duplicate ends the walk without marking it incomplete,
    /// because nothing further can change that answer.
    static func collectFolderMatches<Node>(
        below root: Node, wanted: String, projectName: String?,
        reads: MenuReads<Node>
    ) -> (matches: [(node: Node, title: String)], complete: Bool) {
        var found: [(node: Node, title: String)] = []
        var complete = true
        func visit(_ node: Node, depth: Int) {
            if walkCanStop(matchedTitles: found.map(\.title), wanted: wanted) { return }
            guard depth <= maxMenuDepth, !reads.deadlinePassed() else {
                complete = false
                return
            }
            var isItem = false
            switch reads.isMenuItem(node) {
            case .value(let item): isItem = item
            case .absent, .unreadable: complete = false
            }
            if isItem {
                switch reads.title(node) {
                case .value(let title):
                    if matches(itemTitle: title, wanted: wanted, projectName: projectName) {
                        found.append((node, title))
                    }
                case .absent: break
                case .unreadable: complete = false
                }
            }
            switch reads.children(node) {
            case .value(let children):
                for child in children { visit(child, depth: depth + 1) }
            case .absent: break
            case .unreadable: complete = false
            }
        }
        visit(root, depth: 0)
        return (found, complete)
    }

    /// The pick walk over the Window menu: every menu item is an entry, its
    /// title nil when it cannot be read or is absent (`exactSelection` then
    /// refuses). `complete` turns false on the same conditions as the folder
    /// walk, and an unreadable role likewise still descends, so a duplicate
    /// below it is not missed.
    static func collectExactEntries<Node>(
        below root: Node, reads: MenuReads<Node>
    ) -> (entries: [(node: Node, title: String?)], complete: Bool) {
        var entries: [(node: Node, title: String?)] = []
        var complete = true
        func visit(_ node: Node, depth: Int) {
            guard depth <= maxMenuDepth, !reads.deadlinePassed() else {
                complete = false
                return
            }
            var isItem = false
            switch reads.isMenuItem(node) {
            case .value(let item): isItem = item
            case .absent, .unreadable: complete = false
            }
            if isItem {
                switch reads.title(node) {
                case .value(let title): entries.append((node, title))
                case .absent: entries.append((node, nil))
                case .unreadable:
                    entries.append((node, nil))
                    complete = false
                }
            }
            switch reads.children(node) {
            case .value(let children):
                for child in children { visit(child, depth: depth + 1) }
            case .absent: break
            case .unreadable: complete = false
            }
        }
        visit(root, depth: 0)
        return (entries, complete)
    }
}
