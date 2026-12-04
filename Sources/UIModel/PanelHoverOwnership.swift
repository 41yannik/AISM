import Foundation

/// Identity of one tracking-view instance for its whole lifetime.
///
/// SwiftUI can rebuild the AppKit tracking view of a row while the pointer
/// rests still. Row identity alone cannot tell the new view's enter from the
/// old view's teardown exit; this identity can.
public struct HoverSourceID: Hashable, Sendable {
    public let rawValue: UUID

    /// A fresh identifier for a newly created tracking view. No shared
    /// counter: nothing here needs a lock or a global.
    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// Which row currently owns hover and which view instance claimed it.
public struct HoverOwnership: Equatable, Sendable {
    public let rowID: String
    public let sourceID: HoverSourceID

    public init(rowID: String, sourceID: HoverSourceID) {
        self.rowID = rowID
        self.sourceID = sourceID
    }
}

public enum HoverOwnershipEvent: Equatable, Sendable {
    /// The pointer is inside this view's slot.
    case entered(rowID: String, sourceID: HoverSourceID)
    /// The pointer left this view's slot.
    case exited(rowID: String, sourceID: HoverSourceID)
    /// The view is leaving its window (teardown, row removal, mode change).
    case removed(rowID: String, sourceID: HoverSourceID)
    /// Panel hidden, mode changed or hover suppressed centrally.
    case clear
}

/// Pure ownership arbitration. AppKit supplies events; this decides whether
/// they are current.
public enum PanelHoverOwnershipReducer {
    /// An enter always transfers ownership, including from an older view of
    /// the same row. An exit or removal releases ownership only when both the
    /// row and the exact view instance still own it, so a late teardown from
    /// a replaced view cannot clear its successor.
    public static func reduce(
        _ current: HoverOwnership?,
        _ event: HoverOwnershipEvent
    ) -> HoverOwnership? {
        switch event {
        case .entered(let rowID, let sourceID):
            return HoverOwnership(rowID: rowID, sourceID: sourceID)
        case .exited(let rowID, let sourceID), .removed(let rowID, let sourceID):
            guard let current,
                current.rowID == rowID,
                current.sourceID == sourceID
            else { return current }
            return nil
        case .clear:
            return nil
        }
    }

    /// A rows refresh can remove the owning session without AppKit delivering
    /// an exit for the disappearing tracking view. Never retain ownership for
    /// a row that is no longer rendered.
    public static func retained(
        _ current: HoverOwnership?,
        availableRowIDs: Set<String>
    ) -> HoverOwnership? {
        guard let current, availableRowIDs.contains(current.rowID) else { return nil }
        return current
    }
}
