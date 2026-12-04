import Foundation
import DomainCore

public enum SessionSignalState: String, Equatable, Sendable, CaseIterable {
    case working
    case needsInput
    case finished
    case idle
    case error
    case uncertain
    /// A finished turn old enough that the result has stopped being current
    /// (`SessionSort.isInactive`). Derived from age at projection time, never
    /// stored: the underlying claim stays `.turnFinished`.
    case inactive
    /// The main turn is finished but sub-agents of this session are still
    /// appending to their transcripts (`SessionSort.isBackgroundActive`).
    /// Derived at projection time; the stored claim stays `.turnFinished`.
    case backgroundActive

    public var animates: Bool {
        switch self {
        case .working, .needsInput, .backgroundActive: return true
        case .finished, .idle, .error, .uncertain, .inactive: return false
        }
    }
}

/// Everything the hover window shows. Content-free: identifiers, paths and
/// durations only, never anything from the conversation.
public struct SessionDetail: Equatable, Sendable {
    /// Ordered label/value pairs, ready to render.
    public var lines: [(label: String, value: String)]

    public static func == (lhs: SessionDetail, rhs: SessionDetail) -> Bool {
        lhs.lines.map { [$0.label, $0.value] } == rhs.lines.map { [$0.label, $0.value] }
    }

    public init(lines: [(label: String, value: String)]) {
        self.lines = lines
    }
}

/// Why a row cannot open a window. A missing Codex project path is not a
/// subagent, and the spoken label must not say that it is.
public enum NavigationBlockCopy {
    public static func label(canNavigate: Bool, isSubagentDerived: Bool) -> String {
        if canNavigate { return "" }
        if isSubagentDerived { return "Nebenagent-Status ohne direktes Fenster" }
        return "Projektpfad fehlt, Sprung nicht möglich"
    }
}

public struct SessionRowModel: Equatable, Identifiable {
    public let id: String
    public let signalState: SessionSignalState
    public let name: String
    /// The client (the process that owns the session). Never replaced by the
    /// model: usage and limit lookups key on it.
    public let providerName: String
    /// Readable name of a proven model identity, shown beside the client.
    /// Nil when no structured field proved one (or two contradicted).
    public var modelName: String?
    /// "Client · Model" when a model is proven, else the client alone.
    public var clientAndModelText: String {
        guard let modelName, !providerName.isEmpty else { return providerName }
        return "\(providerName) · \(modelName)"
    }
    public let sessionHint: String?
    public let activityLabel: String
    public let durationText: String
    public let confidenceText: String
    /// Host/window short label for the board column (e.g. "VS Code").
    public let windowLabel: String
    /// Drives how confident the signal button is allowed to LOOK. Aged
    /// evidence is dimmed rather than shown at full strength (STATE-001).
    public let confidence: Confidence
    public let accessibilityLabel: String
    public let canAcknowledge: Bool
    /// False for a child-derived aggregate until the selected member's exact
    /// window binding is retained by the projection.
    public let canNavigate: Bool
    public let isSubagentDerived: Bool
    /// Spoken reason when the row cannot jump. Empty when it can.
    public var blockedNavigationLabel: String {
        NavigationBlockCopy.label(
            canNavigate: canNavigate, isSubagentDerived: isSubagentDerived)
    }
    /// Shown in the hover window. Empty for rows built by older call sites.
    public var detail = SessionDetail(lines: [])
    /// Optional account/session usage for the hover card only.
    public var usage: SessionUsagePresentation?
    /// Aged finished session (presentation rest); beacon dims without recoloring.
    public var isResting: Bool = false
    /// Background work was observed behind the ended main turn and its
    /// completion is unverified. The label already carries the qualifier;
    /// this flag lets surfaces that print their own status word add it too.
    public var backgroundCompletionUnverified: Bool = false
    /// What the rail order was computed from. Nil for hand-built rows.
    public var orderKey: PanelOrderKey?

    public init(
        id: String, signalState: SessionSignalState, name: String,
        providerName: String = "", sessionHint: String? = nil,
        activityLabel: String,
        durationText: String, confidenceText: String, accessibilityLabel: String,
        confidence: Confidence = .exact,
        windowLabel: String = "—",
        canNavigate: Bool = true,
        isSubagentDerived: Bool = false,
        isResting: Bool = false
    ) {
        self.id = id
        self.signalState = signalState
        self.name = name
        self.providerName = providerName
        self.sessionHint = sessionHint
        self.activityLabel = activityLabel
        self.durationText = durationText
        self.confidenceText = confidenceText
        self.windowLabel = windowLabel
        self.confidence = confidence
        self.accessibilityLabel = accessibilityLabel
        self.canAcknowledge = false
        self.canNavigate = canNavigate
        self.isSubagentDerived = isSubagentDerived
        self.isResting = isResting
    }

    public init(
        id: String, signalState: SessionSignalState, name: String, providerName: String,
        sessionHint: String? = nil,
        activityLabel: String, durationText: String, confidenceText: String,
        accessibilityLabel: String, canAcknowledge: Bool,
        confidence: Confidence = .exact,
        detail: SessionDetail = SessionDetail(lines: []),
        windowLabel: String = "—",
        canNavigate: Bool = true,
        isSubagentDerived: Bool = false,
        isResting: Bool = false
    ) {
        self.id = id
        self.signalState = signalState
        self.name = name
        self.providerName = providerName
        self.sessionHint = sessionHint
        self.activityLabel = activityLabel
        self.durationText = durationText
        self.confidenceText = confidenceText
        self.windowLabel = windowLabel
        self.confidence = confidence
        self.accessibilityLabel = accessibilityLabel
        self.canAcknowledge = canAcknowledge
        self.canNavigate = canNavigate
        self.isSubagentDerived = isSubagentDerived
        self.detail = detail
        self.isResting = isResting
    }
}

public enum PanelViewModel {
    /// `windowLabels` is passed in rather than resolved here, keyed by storage
    /// key. Resolving a host label means asking libproc for a path per PID, and
    /// this function runs once per second while the panel is open. The caller
    /// owns a `HostWindowLabelCache` so that cost is paid only when a session's
    /// process tree actually changes; the default leaves the column empty,
    /// which keeps this projection pure for tests and the load harness.
    ///
    /// `sessionLabels` is the parallel map for allowlisted chat / thread titles
    /// (storage key → already sanitized text). The caller resolves providers via
    /// `SessionLabelProviding`; this projection never opens files.
    ///
    /// `policy` must be the same one `StatusItemProjection.make` is given, or
    /// the badge counts rows the panel does not show. Both read the rest and
    /// inactive windows from it, so a non-default policy on one side only
    /// would silently split the two surfaces apart.
    public static func rows(
        _ sessions: [EffectiveSession],
        now: Date,
        windowLabels: [String: String] = [:],
        sessionLabels: [String: String] = [:],
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> [SessionRowModel] {
        // Rail order is the owner's (PanelOrdering), not SessionSort's urgency
        // order, which the CLI keeps. Closed and aged-out rows are still
        // hidden by the same `shouldPresent` filter.
        let keyed = SignalVisibility.filter(
            sessions.filter { SessionSort.shouldPresent($0, now: now, policy: policy) }
        ).map { session -> (EffectiveSession, PanelOrderKey) in
            (
                session,
                PanelOrderKey(
                    id: session.key.storageKey,
                    state: signalState(for: session, now: now, policy: policy),
                    enteredAt: min(session.activityChangedAt, now),
                    startedAt: session.startedAt)
            )
        }.sorted { PanelOrdering.precedes($0.1, $1.1) }
        let visible = keyed.map(\.0)
        let orderKeys = Dictionary(uniqueKeysWithValues: keyed.map { ($0.0.key.storageKey, $0.1) })
        let baseNames = Dictionary(uniqueKeysWithValues: visible.map { ($0.key.storageKey, baseName(for: $0)) })
        let providerProjectCounts = Dictionary(grouping: visible) { session in
            "\(session.key.provider)#\(baseNames[session.key.storageKey] ?? "")"
        }.mapValues(\.count)
        let ordinals = ordinals(visible, baseNames: baseNames)

        return visible.map { session in
            let confidence = confidenceText(for: session)
            let state = signalState(for: session, now: now, policy: policy)
            // The background row's clock must not claim the main turn's age:
            // "Hintergrundarbeit, seit 2h" would assert two hours of
            // background work where the evidence is only the newest append.
            // Anchoring at that append under-claims at most, never over-claims
            // (review finding 2026-08-15).
            let durationAnchor =
                state == .backgroundActive
                ? (session.backgroundActivityAt ?? session.activityChangedAt)
                : session.activityChangedAt
            let duration = DurationFormatter.string(since: durationAnchor, now: now)
            // The derived relabels ride on the same string everything else
            // reads from, so row, hover card, accessibility line and board
            // agree by construction rather than by three parallel edits.
            let baseActivity: String
            switch state {
            case .inactive: baseActivity = ActivityLabel.inactive
            case .backgroundActive: baseActivity = ActivityLabel.backgroundActive
            // Prompted idle projects as finished; its text must say so too.
            case .finished: baseActivity = ActivityLabel.short(.turnFinished)
            case .uncertain:
                let last = ActivityLabel.short(session.activity)
                baseActivity =
                    session.activity == .unknown
                    ? "unklar"
                    : "unklar (zuletzt: \(last))"
            default: baseActivity = ActivityLabel.short(session.activity)
            }
            // Heuristic evidence keeps its colour (a third brightness is not
            // readable on the 9-point dot) and says so in the words.
            let estimated =
                (session.confidence == .heuristic && state != .uncertain)
                ? "\(baseActivity) · geschätzt"
                : baseActivity
            // Main-turn completion is not whole-session completion: without
            // a verified end of the observed background work the row must
            // not read as a plain finish. A qualifier, so blockers keep their
            // primary label first.
            let completionUnverified =
                state != .uncertain
                && SessionSort.isBackgroundCompletionUnverified(
                    session, now: now, policy: policy)
            let activity =
                completionUnverified
                ? "\(estimated) · \(ActivityLabel.backgroundCompletionUnverified)"
                : estimated
            let base = baseNames[session.key.storageKey] ?? session.key.providerSessionID
            let provider = AIProviderCatalog.displayName(for: session.key.provider)
            // The model is a second element beside the client, only when a
            // structured field proved it (`modelIdentity` is nil otherwise).
            let modelName = session.modelIdentity.map(ModelDisplayName.text(for:))
            let clientAndModel = modelName.map { "\(provider) · \($0)" } ?? provider
            let modelAccessibility = modelName.map { ", Modell \($0)" } ?? ""
            let duplicateKey = "\(session.key.provider)#\(base)"
            // Two sessions in the same project must be tellable apart. An
            // ordinal by start time is stable across refreshes and, unlike the
            // provider's own session name, provably content-free.
            let sessionHint =
                providerProjectCounts[duplicateKey, default: 0] > 1
                ? ordinals[session.key.storageKey].map(String.init)
                    ?? shortSessionID(session.key.providerSessionID)
                : nil
            let hintAccessibility = sessionHint.map { ", Session \($0)" } ?? ""
            let fusionAccessibility = accessibilityFusionText(session.fusionDecision)
            let sourceAccessibility =
                session.statusIsSubagentDerived
                ? ", Status von Nebenagent" : ""
            // The ordinal belongs in the NAME, not in a grey secondary line:
            // two chips both reading "AISM" are not tellable apart at a glance.
            let visibleName = sessionHint.map { "\(base) · \($0)" } ?? base
            let window = presentWindowLabel(windowLabels[session.key.storageKey])
            let chatLabel = sessionLabels[session.key.storageKey]
            let canNavigate = navigationIsSafe(for: session)
            var model = SessionRowModel(
                id: session.key.storageKey,
                signalState: state,
                name: visibleName,
                providerName: provider,
                sessionHint: nil,
                activityLabel: activity,
                durationText: duration,
                confidenceText: confidence,
                accessibilityLabel:
                    "\(base), \(provider)\(modelAccessibility)\(hintAccessibility), \(activity), seit \(duration), \(confidence)\(sourceAccessibility)\(fusionAccessibility)",
                // A working session has nothing to acknowledge yet; offering it
                // would let a click clear a badge the session is about to
                // re-raise (localStore conflict case 10).
                canAcknowledge: session.attention == .unseen
                    && session.activity != .working
                    && !session.statusIsSubagentDerived,
                confidence: session.lifecycle == .stale ? .heuristic : session.confidence,
                detail: detail(
                    for: session, provider: clientAndModel, activity: activity,
                    duration: duration, confidence: confidence,
                    windowLabel: window, sessionLabel: chatLabel, now: now),
                windowLabel: window,
                canNavigate: canNavigate,
                isSubagentDerived: session.statusIsSubagentDerived,
                // Meaning stays .finished (not "unklar"); rest only dims the beacon.
                isResting: SessionSort.isResting(session, now: now, policy: policy)
            )
            model.orderKey = orderKeys[session.key.storageKey]
            model.modelName = modelName
            model.backgroundCompletionUnverified = completionUnverified
            return model
        }
    }

    /// Maps pure host labels (`nil`, empty, "—") to the board-facing wording.
    /// `HostWindowLabel.make` keeps returning "—" so pure classification tests stay simple.
    public static func presentWindowLabel(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == "—" { return "kein Fenster" }
        return trimmed
    }

    /// The hover window's content. Kept in UIModel so its wording and its
    /// content-free guarantee are testable without SwiftUI.
    ///
    /// Status and project are the headline facts. An optional allowlisted chat
    /// title sits under project when the caller supplies a sanitized map entry.
    /// Diagnostics (confidence, fusion, raw chat id, free-text hints) stay out
    /// of the hover card so it stays a short overview.
    private static func detail(
        for session: EffectiveSession, provider: String, activity: String,
        duration: String, confidence: String, windowLabel: String,
        sessionLabel: String? = nil, now: Date
    ) -> SessionDetail {
        _ = confidence
        var lines: [(String, String)] = [
            ("Status", activity),
            ("Status seit", duration),
            ("Projekt", projectDisplayName(for: session)),
        ]
        if session.statusIsSubagentDerived {
            lines.append(("Quelle", "Nebenagent"))
        }
        // Only when known: never invent a title or show a session UUID placeholder.
        if let chat = sessionLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
            !chat.isEmpty
        {
            lines.append(("Chat", cappedChatTitle(chat)))
        }
        lines.append(("KI", provider))
        // Always present: prefer provider startedAt, else when activity began.
        // The label is the bare noun; the value is obviously a duration.
        let runningSince = session.startedAt ?? session.activityChangedAt
        lines.append(
            (
                "Sitzung",
                DurationFormatter.string(since: runningSince, now: now)
            ))
        // A nested working directory is deliberately not a card line: the
        // project name already identifies the session, and the subfolder
        // answered no question anyone asked of the card.
        // Only name a real host in the hover card; "kein Fenster" is board-column wording.
        if windowLabel != "kein Fenster" {
            lines.append(("Fenster", windowLabel))
        }
        if let tty = session.tty?.trimmingCharacters(in: .whitespacesAndNewlines),
            !tty.isEmpty
        {
            lines.append(("Terminal", tty))
        }
        return SessionDetail(lines: lines)
    }

    /// One-line budget for the hover card's chat title. The sanitizer owns
    /// what may appear; this cap only keeps the line short. Longer titles are
    /// cut in the middle so both the topic and its tail stay recognizable.
    public static let chatTitleCharacterCap = 48

    public static func cappedChatTitle(_ title: String) -> String {
        let characters = Array(title)
        guard characters.count > chatTitleCharacterCap else { return title }
        let headCount = (chatTitleCharacterCap - 1) / 2
        let tailCount = chatTitleCharacterCap - 1 - headCount
        return String(characters.prefix(headCount)).trimmingCharacters(in: .whitespaces)
            + "…"
            + String(characters.suffix(tailCount)).trimmingCharacters(in: .whitespaces)
    }

    /// Project name only (last path component), never the full workspace path.
    private static func projectDisplayName(for session: EffectiveSession) -> String {
        let root = (session.workspaceRoot ?? session.cwd)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if root.isEmpty { return session.key.providerSessionID }
        return lastPathComponent(root)
    }

    private static func lastPathComponent(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        return URL(fileURLWithPath: trimmed).lastPathComponent
    }

    private static func accessibilityFusionText(_ decision: FusionDecision) -> String {
        if !decision.conflicts.isEmpty {
            return ", Sensorkonflikt, Status nicht eindeutig"
        }
        guard !decision.supportingSensors.isEmpty else { return "" }
        return ", bestätigt durch \(decision.supportingSensors.count) Sensoren"
    }

    /// 1-based position within the sessions that share a visible name,
    /// ordered by when their current activity began. Deterministic, so the
    /// number does not jump between refreshes.
    private static func ordinals(
        _ sessions: [EffectiveSession],
        baseNames: [String: String]
    ) -> [String: Int] {
        var result: [String: Int] = [:]
        let groups = Dictionary(grouping: sessions) { session in
            "\(session.key.provider)#\(baseNames[session.key.storageKey] ?? "")"
        }
        for (_, group) in groups where group.count > 1 {
            let ordered = group.sorted {
                if $0.activityChangedAt != $1.activityChangedAt {
                    return $0.activityChangedAt < $1.activityChangedAt
                }
                return $0.key.storageKey < $1.key.storageKey
            }
            for (index, session) in ordered.enumerated() {
                result[session.key.storageKey] = index + 1
            }
        }
        return result
    }

    private static func baseName(for session: EffectiveSession) -> String {
        let hasPath = !(session.workspaceRoot ?? session.cwd)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasPath ? session.projectName : session.key.providerSessionID
    }

    /// A Codex app-server may hold several rollout files for one visible
    /// editor session. Without the header-derived project path, common process
    /// ancestry can bind such a row to a generic VS Code window at the sole-
    /// candidate threshold. Keep the row informational until its root metadata
    /// is proven; other providers retain their existing navigation policy.
    private static func navigationIsSafe(for session: EffectiveSession) -> Bool {
        guard !session.statusIsSubagentDerived else { return false }
        guard session.key.provider == "codex" else { return true }
        return !(session.workspaceRoot ?? session.cwd)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func shortSessionID(_ value: String) -> String {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > 10 else { return clean }
        return "\(clean.prefix(4))…\(clean.suffix(4))"
    }

    private static func confidenceText(for session: EffectiveSession) -> String {
        // A stale session is uncertain regardless of its recorded confidence.
        if session.lifecycle == .stale { return "veraltet" }
        switch session.confidence {
        case .exact: return "exakt"
        case .heuristic: return "geschätzt"
        case .unknown: return "unklar"
        }
    }

    /// Guard order is load-bearing and must match `StatusItemProjection.role`:
    /// unvouched evidence outranks any age statement, so a stale row stays
    /// "unklar" instead of claiming to be a known-inactive session.
    static func signalState(
        for session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> SessionSignalState {
        if session.lifecycle == .stale || session.confidence == .unknown { return .uncertain }
        // Fresh background evidence beats the age statement, but never the
        // uncertainty exit above.
        if SessionSort.isBackgroundActive(session, now: now, policy: policy) {
            return .backgroundActive
        }
        if SessionSort.isInactive(session, now: now, policy: policy) { return .inactive }
        switch session.activity {
        case .working: return .working
        case .needsInput: return .needsInput
        // A completed turn remains ready even after it was seen. Attention is
        // an internal acknowledgement signal, never the visible status.
        case .turnFinished: return .finished
        case .idle:
            // Never-used idle stays hidden by SignalVisibility. Prompted idle
            // is recovered or test-constructed; production writers already
            // emit turnFinished after work.
            return SessionSort.presentsFinishedTurn(session) ? .finished : .idle
        case .error: return .error
        case .unknown: return .uncertain
        }
    }
}
