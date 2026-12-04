import Foundation

/// Bounded FIFO of applied event IDs with O(1) membership.
///
/// This is an INDEX, not a list that happens to be searched. The reducer asks
/// "have I already applied this event?" for every single event that arrives;
/// with a plain array that question cost up to `maxRecentEventIDs` string
/// comparisons, and the eviction cost another O(n) element shift. Both are now
/// constant, and the persisted shape is unchanged: this encodes and decodes as
/// the same plain JSON array of strings it always was.
public struct RecentEventIndex: Codable, Sendable, ExpressibleByArrayLiteral {
    /// Insertion order, oldest first. Persisted.
    public private(set) var order: [String]
    /// Membership mirror of `order`. Derived, never persisted, always in sync.
    private var member: Set<String>
    /// Index of the oldest live element in `order`. Eviction moves this
    /// forward instead of shifting the array, so dropping the oldest entry is
    /// O(1) amortised rather than O(n).
    private var head: Int

    public init(_ ids: [String] = []) {
        // Deduplicated on the way in. A file with a repeated ID would otherwise
        // leave the mirror smaller than the order, and evicting the first copy
        // would drop an ID that is still present, so an event already applied
        // could be applied a second time.
        var seen = Set<String>()
        self.order = ids.filter { seen.insert($0).inserted }
        self.member = seen
        self.head = 0
    }

    public init(arrayLiteral elements: String...) {
        self.init(elements)
    }

    public func contains(_ id: String) -> Bool { member.contains(id) }

    /// Appends and evicts down to `limit`. Returns false when the ID was
    /// already present, so callers do not need a separate `contains` call.
    @discardableResult
    public mutating func insert(_ id: String, limit: Int) -> Bool {
        guard member.insert(id).inserted else { return false }
        order.append(id)
        evict(to: limit)
        return true
    }

    /// Keeps at most `limit` entries, dropping the oldest first.
    public mutating func evict(to limit: Int) {
        guard limit >= 0 else { return }
        while order.count - head > limit {
            member.remove(order[head])
            head += 1
        }
        compactIfNeeded()
    }

    /// The array only ever grows at the tail, so the dead prefix is reclaimed
    /// in one bulk removal once it dominates. Amortised O(1) per insert.
    private mutating func compactIfNeeded() {
        guard head > 0, head >= order.count / 2 else { return }
        order.removeFirst(head)
        head = 0
    }

    // MARK: Codable — the persisted shape is a plain array of strings

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(try container.decode([String].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Array(order[head...]))
    }
}

/// Sequence access so every existing read site (`count`, `suffix`, iteration,
/// `Set(...)`) keeps working unchanged.
extension RecentEventIndex: RandomAccessCollection {
    public var startIndex: Int { 0 }
    public var endIndex: Int { order.count - head }
    public subscript(position: Int) -> String { order[head + position] }
}

/// Equality is about the persisted content. The membership mirror is derived
/// from it, so comparing it as well would only cost time.
extension RecentEventIndex: Equatable {
    public static func == (lhs: RecentEventIndex, rhs: RecentEventIndex) -> Bool {
        lhs.elementsEqual(rhs)
    }
}
