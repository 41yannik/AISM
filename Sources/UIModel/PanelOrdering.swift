import Foundation

/// What the rail needs to place one dot. `state` is the DISPLAYED signal state
/// (after the uncertainty, background and inactive relabels), never the raw
/// claim, so a stale "working" is ordered as uncertain.
public struct PanelOrderKey: Equatable, Sendable {
    public let id: String
    public let state: SessionSignalState
    /// When the current state began (`activityChangedAt`: the finish instant
    /// for a finished session, not moved by reaffirmation), already clamped to
    /// the projection time so a future stamp cannot pin a dot to the left.
    public let enteredAt: Date
    public let startedAt: Date?

    public init(id: String, state: SessionSignalState, enteredAt: Date, startedAt: Date?) {
        self.id = id
        self.state = state
        self.enteredAt = enteredAt
        self.startedAt = startedAt
    }
}

/// Rail order, left to right (owner decision, 2026-10-02): the most finished
/// session on the left, graded through the other signal colours, active work
/// towards the right, inactive always last.
///
/// Pure and total: the same keys give the same order whatever order they
/// arrive in. The CLI and diagnostics keep `SessionSort` (urgency order); the
/// two differ on purpose. The menu bar also keeps urgency order, so a rail
/// that clips at its maximum width can hide an urgent dot from the rail but
/// not from the menu bar.
public enum PanelOrdering {
    /// Left to right. The ranking is a `switch` without a default, so a new
    /// state cannot be added without deciding where it sorts.
    public static func rank(_ state: SessionSignalState) -> Int {
        switch state {
        case .finished: return 0
        case .needsInput: return 1
        case .error: return 2
        case .backgroundActive: return 3
        case .working: return 4
        case .uncertain: return 5
        case .idle: return 6
        case .inactive: return 7
        }
    }

    /// `lhsBand` and `rhsBand` default to the displayed states. The latch
    /// passes the committed bands instead, so a state that has not yet lasted
    /// long enough does not move its dot.
    public static func precedes(
        _ lhs: PanelOrderKey, band lhsBand: SessionSignalState? = nil,
        _ rhs: PanelOrderKey, band rhsBand: SessionSignalState? = nil
    ) -> Bool {
        let leftBand = lhsBand ?? lhs.state
        let rightBand = rhsBand ?? rhs.state
        if leftBand != rightBand { return rank(leftBand) < rank(rightBand) }
        // Uncertain evidence has no trustworthy instant: its stamp falls back
        // to the last observation, which moves on every scan. No time key, so
        // it can neither jitter nor imply a precision it does not have.
        if leftBand != .uncertain, lhs.enteredAt != rhs.enteredAt {
            return lhs.enteredAt > rhs.enteredAt
        }
        switch (lhs.startedAt, rhs.startedAt) {
        case (let left?, let right?) where left != right: return left < right
        case (.some, .none): return true
        case (.none, .some): return false
        default: break
        }
        return lhs.id < rhs.id
    }

    public static func sorted(_ keys: [PanelOrderKey]) -> [PanelOrderKey] {
        keys.sorted { precedes($0, $1) }
    }
}

/// Keeps the rail still. Two rules on top of the pure order:
///
/// - A state change moves a dot only after the new state has lasted
///   `dwell` seconds, so a session flipping every second does not make dots
///   jump. Until then the dot keeps the band it was committed in.
/// - While `frozen` (the pointer is over a dot) the relative order of the dots
///   already shown does not change; a dot that appears meanwhile is appended
///   and takes its place once the freeze ends.
///
/// New sessions and removed sessions apply immediately. Rows without an order
/// key (hand-built rows) pass through untouched.
public struct PanelOrderLatch {
    public static let dwell: TimeInterval = 3

    private struct Entry {
        var band: SessionSignalState
        var pending: SessionSignalState?
        var pendingSince: Date?
    }

    private var entries: [String: Entry] = [:]
    private var lastOrder: [String] = []

    public init() {}

    public mutating func arrange(
        _ rows: [SessionRowModel], now: Date, frozen: Bool
    ) -> [SessionRowModel] {
        guard rows.allSatisfy({ $0.orderKey != nil }) else { return rows }
        let present = Set(rows.map(\.id))
        entries = entries.filter { present.contains($0.key) }

        for row in rows {
            guard let key = row.orderKey else { continue }
            guard var entry = entries[row.id] else {
                entries[row.id] = Entry(band: key.state)
                continue
            }
            if key.state == entry.band {
                entry.pending = nil
                entry.pendingSince = nil
            } else if entry.pending == key.state, let since = entry.pendingSince {
                if now.timeIntervalSince(since) >= Self.dwell {
                    entry.band = key.state
                    entry.pending = nil
                    entry.pendingSince = nil
                }
            } else {
                entry.pending = key.state
                entry.pendingSince = now
            }
            entries[row.id] = entry
        }

        let natural = rows.sorted { lhs, rhs in
            guard let left = lhs.orderKey, let right = rhs.orderKey else { return false }
            return PanelOrdering.precedes(
                left, band: entries[lhs.id]?.band, right, band: entries[rhs.id]?.band)
        }

        let arranged: [SessionRowModel]
        if frozen, !lastOrder.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            let kept = lastOrder.compactMap { byID[$0] }
            let keptIDs = Set(kept.map(\.id))
            arranged = kept + natural.filter { !keptIDs.contains($0.id) }
        } else {
            arranged = natural
        }
        lastOrder = arranged.map(\.id)
        return arranged
    }
}
