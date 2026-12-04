import Foundation

/// Aggregates only sessions carrying an exact provider parent ID. A missing
/// parent, a cross-provider reference, ambiguity or a cycle leaves the child
/// as its own visible row.
public enum SessionAggregation {
    /// Defensive topology limits. Records beyond either boundary stay visible
    /// as independent sessions; they are never dropped or guessed into a group.
    public static let maximumParentDepth = 16
    public static let maximumChildrenPerRoot = 64

    /// This runs on every published state and on every UI tick, so it works on
    /// KEYS and touches records only where one is actually needed. Sorting the
    /// records themselves moved whole `SessionRecordV3` values — each carrying
    /// two evidence ledgers and a history — through every comparison and swap,
    /// and the grouping copied them again into per-parent arrays. Keys are
    /// strings; the records stay where they are.
    public static func records(
        _ sessions: [String: SessionRecordV3]
    ) -> [SessionRecordV3] {
        let orderedKeys = sessions.keys.sorted()

        // Fast path: with no parent anywhere there is nothing to group, which
        // is the shape of almost every real state. It skips the grouping, the
        // two set builds and the merge scan entirely.
        var anyParent = false
        for key in orderedKeys where sessions[key]?.evidence.metadata.parentSessionID != nil {
            anyParent = true
            break
        }
        guard anyParent else {
            return orderedKeys.compactMap { sessions[$0] }
        }

        var childKeysByRoot: [String: [String]] = [:]
        var standaloneKeys: [String] = []
        var childKeys: Set<String> = []

        for key in orderedKeys {
            guard let record = sessions[key] else { continue }
            guard let rootKey = exactRootKey(of: key, record: record, sessions: sessions),
                rootKey != key
            else {
                standaloneKeys.append(key)
                continue
            }
            guard
                childKeysByRoot[rootKey, default: []].count
                    < maximumChildrenPerRoot
            else {
                standaloneKeys.append(key)
                continue
            }
            childKeysByRoot[rootKey, default: []].append(key)
            childKeys.insert(key)
        }

        var result: [SessionRecordV3] = []
        result.reserveCapacity(standaloneKeys.count)
        var emitted: Set<String> = []
        for key in standaloneKeys where !childKeys.contains(key) {
            guard var root = sessions[key] else { continue }
            // `orderedKeys` is already sorted, and children were appended in
            // that order, so the group needs no second sort.
            for (index, childKey) in (childKeysByRoot[key] ?? []).enumerated() {
                guard let child = sessions[childKey] else { continue }
                merge(child: child, index: index, into: &root)
            }
            emitted.insert(key)
            result.append(root)
        }
        // A defensive fallback: no record is dropped if malformed parent
        // topology prevented its root from reaching `standalone`.
        for key in orderedKeys where !emitted.contains(key) && !childKeys.contains(key) {
            if let record = sessions[key] { result.append(record) }
        }
        return result
    }

    private static func exactRootKey(
        of key: String,
        record: SessionRecordV3,
        sessions: [String: SessionRecordV3]
    ) -> String? {
        // Status aggregation is only safe while every member has an
        // unambiguously live lifecycle. Otherwise the root lifecycle could
        // hide a live child or make a stale child look live. Divergent members
        // stay as separate rows instead of borrowing each other's liveness.
        guard hasUnambiguousLiveLiveness(record) else { return nil }
        // Walks by key so no record is copied while climbing the chain.
        var currentKey = key
        var currentProvider = record.identity.key.provider
        var currentParentID = record.evidence.metadata.parentSessionID
        var visited: Set<String> = [key]
        var foundParent = false
        var depth = 0
        while let parentID = currentParentID {
            guard depth < maximumParentDepth else { return nil }
            depth += 1
            let parentKey = SessionKey(
                provider: currentProvider,
                providerSessionID: parentID
            ).storageKey
            guard visited.insert(parentKey).inserted,
                let parent = sessions[parentKey],
                hasUnambiguousLiveLiveness(parent)
            else {
                return nil
            }
            foundParent = true
            currentKey = parentKey
            currentProvider = parent.identity.key.provider
            currentParentID = parent.evidence.metadata.parentSessionID
        }
        return foundParent ? currentKey : nil
    }

    private static func hasUnambiguousLiveLiveness(_ record: SessionRecordV3) -> Bool {
        let decision = FusionEngine.decide(
            statusLedger: [:],
            liveness: record.evidence.liveness,
            livenessLedger: record.evidence.livenessLedger,
            now: record.evidence.metadata.lastObservedAt)
        return decision.lifecycle == .live && decision.conflicts.isEmpty
    }

    private static func merge(
        child: SessionRecordV3,
        index: Int,
        into root: inout SessionRecordV3
    ) {
        for evidence in child.evidence.statusLedger.values {
            // A child completion is not a root completion. Positive activity,
            // actionable input and errors do affect what the user must see.
            switch evidence.activity {
            case .working, .needsInput, .error:
                break
            case .turnFinished, .idle, .unknown:
                continue
            }
            // Child evidence is ADDED, never substituted: removing root slots
            // by age would let a busy subagent erase the parent's pending
            // permission prompt. `FusionEngine` arbitrates between the origins
            // by urgency, using the marker below to tell them apart.
            var projected = evidence
            projected.sensor = SensorID(
                kind: evidence.sensor.kind,
                instance: "subagent-\(index)-\(evidence.sensor.instance)")
            projected.capabilities.insert(.subagentDerived)
            root.evidence.statusLedger[projected.sensor.storageKey] = projected
        }
        if let childAttention = child.evidence.attention,
            childAttention.state == .unseen,
            childAttention.observedAt
                >= (root.evidence.attention?.observedAt ?? .distantPast)
        {
            root.evidence.attention = childAttention
        }
        root.evidence.metadata.lastObservedAt = max(
            root.evidence.metadata.lastObservedAt,
            child.evidence.metadata.lastObservedAt)
    }
}
