import Foundation
import DomainCore
import AdapterCore
import Persistence

/// Where the user was before a jump, so it can be offered back afterwards.
public struct NavigationOrigin: Equatable, Sendable {
    public var bundleID: String?
    public var processIdentifier: Int32?
    /// Display name, shown to the user. Never persisted.
    public var label: String

    public init(bundleID: String?, processIdentifier: Int32? = nil, label: String) {
        self.bundleID = bundleID
        self.processIdentifier = processIdentifier
        self.label = label
    }
}

/// One entry of the manual window chooser. It names a window by its folder
/// label only; titles and paths never reach it. In memory only.
public struct WindowChooserOption: Equatable, Sendable {
    public var token: WindowToken
    public var hostBundleID: String
    public var title: String

    public init(token: WindowToken, hostBundleID: String, title: String) {
        self.token = token
        self.hostBundleID = hostBundleID
        self.title = title
    }
}

/// An executable, in-memory recovery action. It carries only an opaque storage
/// key; paths and window titles never enter feedback or persistence.
public enum NavigationRemedy: Equatable, Sendable {
    case retry(storageKey: String)
    case requestAccessibility(storageKey: String)
    case openAccessibilitySettings(storageKey: String)
    case requestScreenRecording(storageKey: String)
    case openScreenRecordingSettings(storageKey: String)
    case openAutomationSettings(storageKey: String)
    case openInNewWindow(storageKey: String)
    case selectWindowManually(storageKey: String)
    case acknowledge(storageKey: String)

    public var title: String {
        switch self {
        case .retry: return "Erneut versuchen"
        case .requestAccessibility: return "Zugriff erlauben"
        case .openAccessibilitySettings: return "Systemeinstellungen öffnen"
        case .requestScreenRecording: return "Fensterzugriff erlauben"
        case .openScreenRecordingSettings: return "Bildschirmfreigabe öffnen"
        case .openAutomationSettings: return "Automation öffnen"
        case .openInNewWindow: return "In neuem Fenster öffnen"
        case .selectWindowManually: return "Fenster auswählen"
        case .acknowledge: return "Als gesehen markieren"
        }
    }

    public var telemetryIdentifier: String {
        switch self {
        case .retry: return "retry"
        case .requestAccessibility: return "requestAccessibility"
        case .openAccessibilitySettings: return "openAccessibilitySettings"
        case .requestScreenRecording: return "requestScreenRecording"
        case .openScreenRecordingSettings: return "openScreenRecordingSettings"
        case .openAutomationSettings: return "openAutomationSettings"
        case .openInNewWindow: return "openInNewWindow"
        case .selectWindowManually: return "selectWindowManually"
        case .acknowledge: return "acknowledge"
        }
    }

    /// Permission remedies stay on screen long enough to read. A retry does not.
    public var holdsAttention: Bool {
        switch self {
        case .requestAccessibility, .openAccessibilitySettings,
            .requestScreenRecording, .openScreenRecordingSettings,
            .openAutomationSettings:
            return true
        case .retry, .openInNewWindow, .selectWindowManually, .acknowledge:
            return false
        }
    }
}

public struct NavigationFeedback: Equatable, Sendable {
    public var message: String
    public var cause: NavigationFailureClass
    /// When nil the toast is informational only (no remedy buttons): used for
    /// "already here" and brief success flashes that auto-dismiss.
    public var primary: NavigationRemedy?
    public var secondary: NavigationRemedy?

    public init(
        message: String,
        cause: NavigationFailureClass,
        primary: NavigationRemedy? = nil,
        secondary: NavigationRemedy? = nil
    ) {
        self.message = message
        self.cause = cause
        self.primary = primary
        self.secondary = secondary
    }

    /// No actions: a short status pulse, not a failure dialog.
    public var isInformational: Bool { primary == nil }
}

/// Transactional click flow: plan -> activate -> raise -> verify -> only a
/// VERIFIED switch earns markSeen for exactly this one session. Ambiguous or
/// unavailable resolutions never navigate. Acknowledgement is a separate UI
/// action, so a failed navigation can never silently change attention.
@MainActor
public final class NavigationController {

    public struct Hooks {
        public var isTrusted: () -> Bool
        public var isScreenRecordingTrusted: () -> Bool
        /// True only when this refused session belongs to a host whose exact
        /// WindowServer project title is permission-gated.
        public var needsScreenRecording: (String) -> Bool
        public var resolution: (String) -> WindowResolution?
        /// The channels this build can use, unranked. Ordering is the
        /// planner's job.
        public var channels: () -> [any NavigationChannel]
        /// Enriches a fingerprint with what the channels need: host family,
        /// workspace path, tty. The controller itself never reads them.
        public var channelTarget: (String, WindowFingerprint) -> NavigationTarget
        /// Optional structured recovery target for a refused resolution.
        /// It is eligible only for a confirmed-live Apple Terminal session
        /// with a plausible TTY. Application-only recovery is never allowed.
        public var recoveryTarget: (String, WindowResolution?) -> NavigationTarget?
        /// Makes the target's token comparable with what `observeFrontmost`
        /// reports. Returns false when the window could not be bound, which is
        /// the difference between "wrong window" and "cannot tell".
        public var bindTarget: (WindowFingerprint) async -> Bool
        public var observeFrontmost: () async -> (bundleID: String?, focusedWindowToken: WindowToken?)
        public var markSeen: (String) -> Void
        public var feedback: (NavigationFeedback?) -> Void
        /// Called when navigation could not happen. Acknowledging is the user's
        /// fallback, so a session whose window cannot be found is never stuck
        /// as unseen (FUNC-004).
        public var offerAcknowledge: (String) -> Void
        /// Whether "Als gesehen markieren" would change anything for this
        /// session. A working or already-seen session gets no such button:
        /// clicking it did nothing.
        public var canAcknowledge: (String) -> Bool
        /// Folder label and window-server order for the manual chooser.
        public var windowLabel: (WindowToken) -> WindowLabel?
        /// Asks the system for Accessibility. Only ever called straight out of
        /// a click on a session, which is the explicit user action the prompt
        /// rule requires.
        public var requestTrust: (String) -> Void
        /// Requests Screen Recording from the same explicit click, after the
        /// permission-free resolver could not identify an editor project.
        public var requestScreenRecording: (String) -> Void
        /// Runs one fresh AX pass and returns once its result is published.
        /// Resolutions are a cache refreshed on a timer, so a click can arrive
        /// while it still holds a verdict from before the permission existed.
        public var refreshResolutions: () async -> Void
        /// Records the outcome of every attempt, including refusals. Without
        /// this a failed jump left no trace at all and could not be diagnosed.
        public var recordOutcome: (NavigationOutcomeRecord) -> Void
        /// Reads and remembers where the user is right now, BEFORE anything is
        /// brought forward. nil when there is nothing to go back to.
        public var captureOrigin: () -> NavigationOrigin?
        /// Offers the user the way back. Only ever called after a VERIFIED
        /// jump: an offer to undo something that did not happen would be a lie.
        public var offerReturn: (NavigationOrigin) -> Void
        public var now: () -> Date

        public init(
            isTrusted: @escaping () -> Bool,
            isScreenRecordingTrusted: @escaping () -> Bool = { true },
            needsScreenRecording: @escaping (String) -> Bool = { _ in false },
            resolution: @escaping (String) -> WindowResolution?,
            channels: @escaping () -> [any NavigationChannel],
            channelTarget: @escaping (String, WindowFingerprint) -> NavigationTarget,
            recoveryTarget: @escaping (String, WindowResolution?) -> NavigationTarget? = { _, _ in nil },
            bindTarget: @escaping (WindowFingerprint) async -> Bool = { _ in true },
            observeFrontmost: @escaping () async -> (bundleID: String?, focusedWindowToken: WindowToken?),
            markSeen: @escaping (String) -> Void,
            feedback: @escaping (NavigationFeedback?) -> Void,
            offerAcknowledge: @escaping (String) -> Void = { _ in },
            canAcknowledge: @escaping (String) -> Bool = { _ in true },
            windowLabel: @escaping (WindowToken) -> WindowLabel? = { _ in nil },
            requestTrust: @escaping (String) -> Void = { _ in },
            requestScreenRecording: @escaping (String) -> Void = { _ in },
            refreshResolutions: @escaping () async -> Void = {},
            recordOutcome: @escaping (NavigationOutcomeRecord) -> Void = { _ in },
            captureOrigin: @escaping () -> NavigationOrigin? = { nil },
            offerReturn: @escaping (NavigationOrigin) -> Void = { _ in },
            now: @escaping () -> Date = { Date() }
        ) {
            self.isTrusted = isTrusted
            self.isScreenRecordingTrusted = isScreenRecordingTrusted
            self.needsScreenRecording = needsScreenRecording
            self.resolution = resolution
            self.channels = channels
            self.channelTarget = channelTarget
            self.recoveryTarget = recoveryTarget
            self.bindTarget = bindTarget
            self.observeFrontmost = observeFrontmost
            self.markSeen = markSeen
            self.feedback = feedback
            self.offerAcknowledge = offerAcknowledge
            self.canAcknowledge = canAcknowledge
            self.windowLabel = windowLabel
            self.requestTrust = requestTrust
            self.requestScreenRecording = requestScreenRecording
            self.refreshResolutions = refreshResolutions
            self.recordOutcome = recordOutcome
            self.captureOrigin = captureOrigin
            self.offerReturn = offerReturn
            self.now = now
        }
    }

    private let hooks: Hooks
    /// First verification is immediate. Remaining values are absolute
    /// deadlines from channel start, capped at the agreed 1.2 s budget.
    private let verificationDeadlinesMillis = [0, 25, 75, 150, 300, 600, 1_200]
    private var latestAttemptID: UUID?
    /// The actuation a still-running attempt issued, so a newer click can end
    /// it at once instead of after it finishes.
    ///
    /// `isCurrent` alone only stops a superseded attempt from REPORTING; the
    /// AppleScript terminal channel is awaited to completion before its
    /// cancellation runs, so its `activate` still landed and moved the user to
    /// the tab they had already clicked away from. Cancelling here terminates
    /// the osascript process while it runs, which is the only thing that
    /// prevents the late focus.
    private var activeActuation: (id: UUID, actuation: NavigationActuation)?
    /// The window the user picked for a session whose match stayed ambiguous,
    /// stored only after that pick produced a VERIFIED jump. In memory only;
    /// checked at click time and dropped unless the resolution is still
    /// ambiguous with this window among the candidates, and dropped when a
    /// jump to it fails.
    private var rememberedPicks: [String: WindowToken] = [:]

    public init(hooks: Hooks) {
        self.hooks = hooks
    }

    public func navigate(storageKey: String) async {
        let attemptID = UUID()
        // Synchronous on the main actor and BEFORE the first suspension: the
        // superseded attempt can neither actuate further nor report.
        supersedeActiveActuation()
        latestAttemptID = attemptID
        let startedAt = hooks.now()
        let origin = hooks.captureOrigin()
        // Immediate visual response to the click: remove an older remedy in
        // the same frame before any resolver/channel work begins.
        hooks.feedback(nil)
        await navigate(
            storageKey: storageKey,
            attemptID: attemptID,
            startedAt: startedAt,
            origin: origin,
            mayRequestAccessibility: true,
            mayRequestScreenRecording: true)
    }

    /// The remembered pick for a session, if any. Internal: only the tests
    /// read it (through `@testable`); it never leaves memory.
    func rememberedPick(for storageKey: String) -> WindowToken? {
        rememberedPicks[storageKey]
    }

    /// The windows an ambiguous match left open, best score first. Empty when
    /// the current resolution is not ambiguous: there is nothing to choose.
    /// Windows sharing a folder name are numbered in window-server order,
    /// front to back.
    public func chooserOptions(storageKey: String) -> [WindowChooserOption] {
        // A pick can only be raised through Accessibility. Without it the
        // chooser would offer windows nothing can bring forward.
        guard hooks.isTrusted(),
            case .ambiguous(let ranked)? = hooks.resolution(storageKey),
            !ranked.isEmpty
        else { return [] }
        let labels = ranked.map { hooks.windowLabel($0.fingerprint.windowToken) }
        let names = labels.map { $0?.name ?? "Fenster" }
        var numbers: [Int: Int] = [:]
        for name in Set(names) {
            let group = names.indices.filter { names[$0] == name }
            guard group.count > 1 else { continue }
            let frontToBack = group.sorted {
                (labels[$0]?.order ?? Int.max, $0) < (labels[$1]?.order ?? Int.max, $1)
            }
            for (position, index) in frontToBack.enumerated() {
                numbers[index] = position + 1
            }
        }
        return ranked.enumerated().map { index, candidate in
            let bundleID = candidate.fingerprint.hostBundleID
            let host = HostCatalog.profile(bundleID: bundleID)?.displayName
            var title = names[index]
            if let number = numbers[index] { title += " (\(number))" }
            if let host { title += " · \(host)" }
            return WindowChooserOption(
                token: candidate.fingerprint.windowToken,
                hostBundleID: bundleID,
                title: title)
        }
    }

    /// Jumps to the window the user picked from the chooser, and to nothing
    /// else. The pick must still be a candidate after a fresh scan; it is
    /// raised only through Accessibility, which addresses that exact token,
    /// and it earns Seen only through the usual verification.
    public func navigate(storageKey: String, pickedWindow token: WindowToken) async {
        let attemptID = UUID()
        supersedeActiveActuation()
        latestAttemptID = attemptID
        let startedAt = hooks.now()
        let origin = hooks.captureOrigin()
        hooks.feedback(nil)
        // A new explicit pick replaces whatever was chosen before, at once:
        // if this one fails, no older window may be reused silently.
        rememberedPicks[storageKey] = nil
        await hooks.refreshResolutions()
        guard isCurrent(attemptID) else { return }
        await navigateToPick(
            storageKey: storageKey, token: token, attemptID: attemptID,
            startedAt: startedAt, origin: origin)
    }

    /// The fresh fingerprint for a picked token, or nil when the window is no
    /// longer a candidate or the scan is too old to act on.
    static func pickedTarget(
        _ token: WindowToken, in resolution: WindowResolution?, now: Date,
        freshness: TimeInterval = 10
    ) -> WindowFingerprint? {
        let fingerprint: WindowFingerprint?
        switch resolution {
        case .ambiguous(let candidates)?:
            fingerprint =
                candidates.first { $0.fingerprint.windowToken == token }?
                .fingerprint
        case .unique(let candidate, _, _)? where candidate.windowToken == token:
            fingerprint = candidate
        default:
            fingerprint = nil
        }
        guard let fingerprint else { return nil }
        let age = now.timeIntervalSince(fingerprint.capturedAt)
        guard age >= 0, age <= freshness else { return nil }
        return fingerprint
    }

    private func navigateToPick(
        storageKey: String, token: WindowToken, attemptID: UUID,
        startedAt: Date, origin: NavigationOrigin?
    ) async {
        guard hooks.isTrusted() else {
            // Only Accessibility can raise a picked window. Say so and offer
            // the permission instead of a retry that can never work.
            let feedback = Self.feedback(
                for: .unavailable(.axDenied), storageKey: storageKey)
            deliver(feedback, storageKey: storageKey)
            hooks.offerAcknowledge(storageKey)
            record(
                .refused, .accessibilityDenied, host: nil, since: startedAt,
                attempts: 0, attemptID: attemptID,
                selectedRemedy: feedback.primary?.telemetryIdentifier)
            return
        }
        guard
            let target = Self.pickedTarget(
                token, in: hooks.resolution(storageKey), now: hooks.now())
        else {
            if rememberedPicks[storageKey] == token {
                rememberedPicks[storageKey] = nil
            }
            let options = chooserOptions(storageKey: storageKey)
            deliver(
                NavigationFeedback(
                    message: "Gewähltes Fenster nicht mehr vorhanden",
                    cause: .unbound,
                    primary: options.isEmpty
                        ? .retry(storageKey: storageKey)
                        : .selectWindowManually(storageKey: storageKey),
                    secondary: .acknowledge(storageKey: storageKey)),
                storageKey: storageKey)
            hooks.offerAcknowledge(storageKey)
            record(
                .refused, .unbound, host: nil, since: startedAt, attempts: 0,
                attemptID: attemptID,
                selectedRemedy: NavigationRemedy.selectWindowManually(
                    storageKey: storageKey
                ).telemetryIdentifier)
            return
        }
        var channelTarget = hooks.channelTarget(storageKey, target)
        // A picked window is addressed by its own identity only: no
        // folder-name fallback that could press its same-named sibling.
        channelTarget.requiresExactWindowIdentity = true
        if !Self.requiresTabReadback(channelTarget), await isAlreadyAt(target) {
            guard isCurrent(attemptID) else { return }
            rememberedPicks[storageKey] = token
            hooks.markSeen(storageKey)
            hooks.feedback(
                NavigationFeedback(
                    message: "Bereits in diesem Fenster",
                    cause: .noFailure,
                    primary: nil))
            record(
                .verified, .noFailure, host: target.hostBundleID,
                since: startedAt, attempts: 0, attemptID: attemptID,
                selectedRemedy: nil)
            return
        }
        guard isCurrent(attemptID) else { return }
        var verified = false
        let handled = await runChannels(
            storageKey: storageKey, target: channelTarget,
            fingerprint: target, startedAt: startedAt, origin: origin,
            attemptID: attemptID,
            allowedChannelIDs: [.accessibility],
            onVerified: { verified = true })
        // A newer click owns the remembered pick now; a superseded attempt
        // must neither store nor clear it.
        guard isCurrent(attemptID) else { return }
        if verified {
            rememberedPicks[storageKey] = token
        } else if rememberedPicks[storageKey] == token {
            rememberedPicks[storageKey] = nil
        }
        if !handled {
            refuse(
                storageKey, .unavailable(.adapterMissing),
                host: target.hostBundleID, since: startedAt,
                attemptID: attemptID)
        }
    }

    private func navigate(
        storageKey: String,
        attemptID: UUID,
        startedAt: Date,
        origin: NavigationOrigin?,
        mayRequestAccessibility: Bool,
        mayRequestScreenRecording: Bool,
        inventoryIsFresh: Bool = false
    ) async {
        guard isCurrent(attemptID) else { return }
        var inventoryIsFresh = inventoryIsFresh
        var plan = NavigationPlanner.plan(hooks.resolution(storageKey), now: hooks.now())
        // The verdict the click found ends a remembered pick unless it is
        // ambiguity. Checked BEFORE the refresh: a refresh that turns
        // "unbound" back into ambiguity must not revive the old pick.
        if case .refuse(.ambiguous) = plan {
        } else {
            rememberedPicks[storageKey] = nil
        }
        if case .refuse(let reason) = plan, Self.shouldRefresh(reason) {
            await hooks.refreshResolutions()
            inventoryIsFresh = true
            guard isCurrent(attemptID) else { return }
            plan = NavigationPlanner.plan(hooks.resolution(storageKey), now: hooks.now())
        }
        // A unique, fresh-enough resolution can still be up to its freshness
        // window old. Re-bind against the current inventory before anything is
        // activated, so a window that closed, moved or got a twin in between
        // cannot be raised from a stale snapshot. The fresh verdict decides:
        // the same or a replaced unique window navigates, anything else
        // refuses with its own reason.
        if case .navigate = plan, !inventoryIsFresh {
            await hooks.refreshResolutions()
            inventoryIsFresh = true
            guard isCurrent(attemptID) else { return }
            plan = NavigationPlanner.plan(hooks.resolution(storageKey), now: hooks.now())
        }
        if let remembered = rememberedPicks[storageKey] {
            // A pick answers exactly one question: which of these ambiguous
            // windows. Any other verdict (a refusal for any other reason, a
            // unique match, even on the same window) ends that question, so
            // a later ambiguity must be answered by a new pick.
            if case .refuse(.ambiguous) = plan,
                case .ambiguous? = hooks.resolution(storageKey),
                Self.pickedTarget(
                    remembered, in: hooks.resolution(storageKey),
                    now: hooks.now()) != nil
            {
                // The user already chose this window for this session, the
                // jump was verified, and it is still one of the candidates.
                await navigateToPick(
                    storageKey: storageKey, token: remembered,
                    attemptID: attemptID, startedAt: startedAt,
                    origin: origin)
                return
            }
            rememberedPicks[storageKey] = nil
        }
        switch plan {
        case .refuse(let reason):
            if let target = hooks.recoveryTarget(
                storageKey, hooks.resolution(storageKey)),
                target.family == .appleTerminal,
                target.sessionIsLive,
                target.tty?.isEmpty == false
            {
                // A live TTY is structured tab identity, independent of the
                // refused AX/window-title resolution. The channel must read
                // that exact TTY back before the attempt can earn Seen.
                if await runChannels(
                    storageKey: storageKey,
                    target: target,
                    fingerprint: target.fingerprint,
                    startedAt: startedAt,
                    origin: origin,
                    attemptID: attemptID,
                    allowedChannelIDs: [.appleScriptTerminal])
                {
                    return
                }
            }
            // WindowServer IDs and owner PIDs remain available without Screen
            // Recording, but foreign window titles may be omitted. Ask only
            // after recovery could not jump, and only from this explicit click.
            if mayRequestScreenRecording,
                hooks.needsScreenRecording(storageKey),
                !hooks.isScreenRecordingTrusted()
            {
                hooks.requestScreenRecording(storageKey)
                if hooks.isScreenRecordingTrusted() {
                    await hooks.refreshResolutions()
                    guard isCurrent(attemptID) else { return }
                    await navigate(
                        storageKey: storageKey,
                        attemptID: attemptID,
                        startedAt: startedAt,
                        origin: origin,
                        mayRequestAccessibility: mayRequestAccessibility,
                        mayRequestScreenRecording: false,
                        inventoryIsFresh: true)
                    return
                }
                let feedback = NavigationFeedback(
                    message: "Fenstertitel für Projektzuordnung nicht freigegeben",
                    cause: .screenRecordingDenied,
                    primary: .openScreenRecordingSettings(
                        storageKey: storageKey),
                    secondary: .retry(storageKey: storageKey))
                hooks.feedback(feedback)
                hooks.offerAcknowledge(storageKey)
                record(
                    .refused, .screenRecordingDenied,
                    host: nil,
                    since: startedAt,
                    attempts: 0,
                    attemptID: attemptID,
                    selectedRemedy: feedback.primary?.telemetryIdentifier)
                return
            }
            // Permission is requested only after the permission-free resolver
            // and channels had their chance. If the system grants it from this
            // explicit click, perform exactly one fresh retry.
            if case .unavailable(.axDenied) = reason,
                mayRequestAccessibility,
                !hooks.isTrusted()
            {
                hooks.requestTrust(storageKey)
                if hooks.isTrusted() {
                    await hooks.refreshResolutions()
                    guard isCurrent(attemptID) else { return }
                    await navigate(
                        storageKey: storageKey,
                        attemptID: attemptID,
                        startedAt: startedAt,
                        origin: origin,
                        mayRequestAccessibility: false,
                        mayRequestScreenRecording: mayRequestScreenRecording,
                        inventoryIsFresh: true)
                    return
                }
            }
            refuse(
                storageKey, reason, host: nil, since: startedAt,
                attemptID: attemptID)
        case .navigate(let target):
            let channelTarget = hooks.channelTarget(storageKey, target)
            // Click on a session whose window is already frontmost: do not
            // re-run an exact channel or disturb the current window.
            // Give a short "already here" pulse and mark seen.
            //
            // Not for a live Terminal tab: its window token names the window,
            // not the selected tab, so "this window is in front" says nothing
            // about which session the user is looking at. Only the TTY
            // read-back of the tab channel may prove that.
            if !Self.requiresTabReadback(channelTarget), await isAlreadyAt(target) {
                guard isCurrent(attemptID) else { return }
                hooks.markSeen(storageKey)
                hooks.feedback(
                    NavigationFeedback(
                        message: "Bereits in diesem Fenster",
                        cause: .noFailure,
                        primary: nil))
                record(
                    .verified, .noFailure,
                    host: target.hostBundleID, since: startedAt, attempts: 0,
                    attemptID: attemptID, selectedRemedy: nil)
                return
            }
            await navigate(
                storageKey: storageKey, to: target,
                channelTarget: channelTarget,
                startedAt: startedAt, origin: origin,
                attemptID: attemptID)
        }
    }

    /// A live Apple Terminal session with a TTY is addressed per TAB, and
    /// tabbed terminal emulators (iTerm2, Ghostty, Warp) have no tab-level
    /// readback channel. Anything that proves only the containing window (the
    /// already-here check, an Accessibility raise) can never earn Seen for
    /// them (C3).
    static func requiresTabReadback(_ target: NavigationTarget) -> Bool {
        switch target.family {
        case .appleTerminal:
            return target.sessionIsLive && target.tty?.isEmpty == false
        case .terminalEmulator:
            return true
        case .vsCodeFamily:
            return false
        }
    }

    /// True when the focused window already matches the planned target token.
    private func isAlreadyAt(_ fingerprint: WindowFingerprint) async -> Bool {
        let observed = await hooks.observeFrontmost()
        if case .verified = NavigationVerifier.verify(
            target: fingerprint,
            observedFrontmostBundleID: observed.bundleID,
            observedFocusedWindowToken: observed.focusedWindowToken)
        {
            return true
        }
        return false
    }

    /// Walks the planned channels until one produces a VERIFIED switch.
    ///
    /// Falling back matters more than picking well: Accessibility fails
    /// outright on the VS Code family (measured `raiseFailed` 0/4), while the
    /// editor's own launcher works there without any permission. Neither is
    /// good enough alone, so the plan tries them in order and every attempt is
    /// recorded separately.
    private func navigate(
        storageKey: String, to fingerprint: WindowFingerprint,
        channelTarget target: NavigationTarget, startedAt: Date,
        origin: NavigationOrigin?, attemptID: UUID
    ) async {
        if await runChannels(
            storageKey: storageKey, target: target,
            fingerprint: fingerprint, startedAt: startedAt, origin: origin,
            attemptID: attemptID)
        {
            return
        }
        refuse(
            storageKey, .unavailable(.adapterMissing),
            host: fingerprint.hostBundleID, since: startedAt,
            attemptID: attemptID)
    }

    private enum ActuationEvent: Sendable {
        case deadline(Int)
        case completion(Result<NavigationEvidence, NavigationChannelFailure>)
    }

    private enum ChannelResult {
        case verified(attempts: Int, verificationMillis: Int)
        case failed(NavigationChannelFailure, attempts: Int)
        case unverified(NavigationFailure, attempts: Int)
        case cancelled
    }

    @discardableResult
    private func runChannels(
        storageKey: String, target channelTarget: NavigationTarget,
        fingerprint: WindowFingerprint, startedAt: Date,
        origin: NavigationOrigin? = nil, attemptID: UUID,
        allowedChannelIDs: Set<NavigationChannelID>? = nil,
        onVerified: () -> Void = {}
    ) async -> Bool {
        let host = fingerprint.hostBundleID
        let channels = NavigationChannelPlanner.plan(
            for: channelTarget, channels: hooks.channels()
        )
        .filter { channel in
            channel.id != .applicationActivation
                && (allowedChannelIDs?.contains(channel.id) ?? true)
        }
        guard !channels.isEmpty else { return false }
        let requiresTabReadback = Self.requiresTabReadback(channelTarget)

        var lastFailure = NavigationFailure.timedOut
        var automationDenied = false
        var accessibilityLost = false
        // Accessibility refused to raise because a sibling window carries the
        // same title. A retry or a pick by that title fails the same way.
        var windowAmbiguous = false
        // Accessibility no longer knows the target's window token: the window
        // closed or was never bound. A retry rescans; nothing was refused.
        var bindingStale = false
        // For a live Terminal tab the tab channel's answer ("tab gone",
        // "Terminal did not answer") is the one that describes the jump. A
        // window-precision fallback after it can only add "cannot tell".
        var tabChannelFailure: NavigationFailure?
        for (fallbackCount, channel) in channels.enumerated() {
            guard isCurrent(attemptID) else { return true }
            let channelStartedAt = hooks.now()
            switch await channel.start(channelTarget) {
            case .failure(let failure):
                guard isCurrent(attemptID) else { return true }
                lastFailure = Self.navigationFailure(for: failure)
                if channel.id == .appleScriptTerminal { tabChannelFailure = lastFailure }
                Self.note(
                    failure, channel: channel.id,
                    automationDenied: &automationDenied,
                    accessibilityLost: &accessibilityLost,
                    windowAmbiguous: &windowAmbiguous,
                    bindingStale: &bindingStale)
                record(
                    .failed, Self.failureClass(for: failure, channel: channel.id),
                    host: host,
                    channel: channel.id, since: channelStartedAt, attempts: 0,
                    apiErrorCode: Self.apiErrorCode(for: failure),
                    attemptID: attemptID, fallbackCount: fallbackCount)
                continue
            case .success(let actuation):
                // From here on a newer click can end this actuation while it
                // is still running, instead of only discarding its result.
                track(actuation, for: attemptID)
                defer { untrack(attemptID) }
                // A click that landed while `start` was in flight has already
                // superseded this attempt and found nothing to cancel yet.
                // Ending it here is what keeps "latest click wins" true for
                // that window too, and it must happen before this attempt
                // waits on a completion nobody is going to act on.
                guard isCurrent(attemptID) else {
                    actuation.cancel()
                    return true
                }
                let commandStartMillis = max(
                    0,
                    Int(
                        hooks.now().timeIntervalSince(channelStartedAt) * 1_000))

                // Terminal's window token identifies only its containing
                // window, not the selected tab. AX therefore cannot upgrade
                // a successful window raise into Seen for this channel: only
                // AppleScriptTerminalChannel's separate, read-only selected
                // TTY verification may do that.
                if channel.id == .appleScriptTerminal {
                    let completion = await actuation.completion()
                    guard isCurrent(attemptID) else {
                        actuation.cancel()
                        return true
                    }
                    switch completion {
                    case .success(let evidence) where evidence.windowVerified:
                        onVerified()
                        hooks.markSeen(storageKey)
                        hooks.feedback(nil)
                        if let origin, origin.bundleID != fingerprint.hostBundleID {
                            hooks.offerReturn(origin)
                        }
                        record(
                            .verified, .noFailure, host: host, channel: channel.id,
                            since: channelStartedAt, attempts: 0,
                            attemptID: attemptID,
                            commandStartMillis: commandStartMillis,
                            verificationMillis: max(
                                0,
                                Int(
                                    hooks.now().timeIntervalSince(channelStartedAt) * 1_000)),
                            fallbackCount: fallbackCount)
                        return true
                    case .success:
                        lastFailure = .unverifiable
                        tabChannelFailure = lastFailure
                        record(
                            .failed, .unverifiable, host: host, channel: channel.id,
                            since: channelStartedAt, attempts: 0,
                            attemptID: attemptID,
                            commandStartMillis: commandStartMillis,
                            fallbackCount: fallbackCount)
                    case .failure(let failure):
                        lastFailure = Self.navigationFailure(for: failure)
                        tabChannelFailure = lastFailure
                        Self.note(
                            failure, channel: channel.id,
                            automationDenied: &automationDenied,
                            accessibilityLost: &accessibilityLost,
                            windowAmbiguous: &windowAmbiguous,
                            bindingStale: &bindingStale)
                        record(
                            .failed, Self.failureClass(for: failure, channel: channel.id),
                            host: host, channel: channel.id, since: channelStartedAt,
                            attempts: 0, apiErrorCode: Self.apiErrorCode(for: failure),
                            attemptID: attemptID,
                            commandStartMillis: commandStartMillis,
                            fallbackCount: fallbackCount)
                    }
                    continue
                }

                let result = await verify(
                    actuation: actuation,
                    fingerprint: fingerprint,
                    channelStartedAt: channelStartedAt,
                    attemptID: attemptID)
                guard isCurrent(attemptID) else {
                    actuation.cancel()
                    return true
                }
                switch result {
                case .verified(let attempts, _) where requiresTabReadback:
                    // The Terminal WINDOW is in front, but its selected tab
                    // may belong to another session. Window precision is at
                    // most "cannot tell" here, never Seen.
                    lastFailure = .unverifiable
                    record(
                        .failed, .unverifiable,
                        host: host, channel: channel.id, since: channelStartedAt,
                        attempts: attempts, attemptID: attemptID,
                        commandStartMillis: commandStartMillis,
                        fallbackCount: fallbackCount)
                case .verified(let attempts, let verificationMillis):
                    onVerified()
                    hooks.markSeen(storageKey)
                    hooks.feedback(nil)
                    if let origin, origin.bundleID != fingerprint.hostBundleID {
                        hooks.offerReturn(origin)
                    }
                    record(
                        .verified, .noFailure, host: host, channel: channel.id,
                        since: channelStartedAt, attempts: attempts,
                        attemptID: attemptID,
                        commandStartMillis: commandStartMillis,
                        verificationMillis: verificationMillis,
                        fallbackCount: fallbackCount)
                    return true
                case .failed(let failure, let attempts):
                    lastFailure = Self.navigationFailure(for: failure)
                    // Trust can vanish after `start` succeeded: the raise
                    // itself then reports the missing permission.
                    Self.note(
                        failure, channel: channel.id,
                        automationDenied: &automationDenied,
                        accessibilityLost: &accessibilityLost,
                        windowAmbiguous: &windowAmbiguous,
                        bindingStale: &bindingStale)
                    record(
                        .failed, Self.failureClass(for: failure, channel: channel.id),
                        host: host, channel: channel.id, since: channelStartedAt,
                        attempts: attempts,
                        apiErrorCode: Self.apiErrorCode(for: failure),
                        attemptID: attemptID,
                        commandStartMillis: commandStartMillis,
                        fallbackCount: fallbackCount)
                case .unverified(let failure, let attempts):
                    lastFailure = failure
                    record(
                        .failed, Self.failureClass(for: failure),
                        host: host, channel: channel.id, since: channelStartedAt,
                        attempts: attempts, attemptID: attemptID,
                        commandStartMillis: commandStartMillis,
                        fallbackCount: fallbackCount)
                case .cancelled:
                    return true
                }
            }
        }
        guard isCurrent(attemptID) else { return true }
        // A live Terminal tab's own answer describes the jump. What the
        // window-precision Accessibility fallback learned after it (a lost
        // grant, a duplicate title, a stale token) must not replace it.
        let fallbackMayAnswer = !requiresTabReadback || tabChannelFailure == nil
        let feedback =
            automationDenied
            ? NavigationFeedback(
                message: "Tabwahl benötigt Automation",
                cause: .automationDenied,
                primary: .selectWindowManually(storageKey: storageKey),
                secondary: .openAutomationSettings(storageKey: storageKey))
            : accessibilityLost && fallbackMayAnswer
                // Trust vanished between the click and the raise. That is the
                // permission's problem, not a refused activation.
                ? Self.feedback(
                    for: .unavailable(.axDenied), storageKey: storageKey)
                : windowAmbiguous && fallbackMayAnswer
                    ? Self.ambiguousWindowFeedback(storageKey: storageKey)
                    : bindingStale && fallbackMayAnswer
                        // The existing stale-binding wording and its retry remedy.
                        ? Self.feedback(for: .stale, storageKey: storageKey)
                        : Self.feedback(
                            for: requiresTabReadback ? (tabChannelFailure ?? lastFailure) : lastFailure,
                            storageKey: storageKey,
                            family: channelTarget.family)
        deliver(feedback, storageKey: storageKey)
        hooks.offerAcknowledge(storageKey)
        return true
    }

    /// Remembers the failures whose remedy is not a retry, whether the
    /// channel reported them from `start` or from its completion.
    private static func note(
        _ failure: NavigationChannelFailure, channel: NavigationChannelID,
        automationDenied: inout Bool, accessibilityLost: inout Bool,
        windowAmbiguous: inout Bool, bindingStale: inout Bool
    ) {
        switch failure {
        case .permissionDenied where channel == .appleScriptTerminal:
            automationDenied = true
        case .permissionDenied where channel == .accessibility:
            accessibilityLost = true
        case .ambiguousWindow:
            windowAmbiguous = true
        case .staleBinding:
            bindingStale = true
        default:
            break
        }
    }

    /// Two windows carry the title the token was stored with, so nothing was
    /// raised. No retry and no manual pick: both resolve through that same
    /// title and would refuse again. The user can only tell the windows apart
    /// on their side (close or rename one) and mark the session seen.
    static func ambiguousWindowFeedback(storageKey: String) -> NavigationFeedback {
        NavigationFeedback(
            message: "Mehrere Fenster passen – gleicher Fenstertitel",
            cause: .ambiguous,
            primary: .acknowledge(storageKey: storageKey))
    }

    private func verify(
        actuation: NavigationActuation,
        fingerprint: WindowFingerprint,
        channelStartedAt: Date,
        attemptID: UUID
    ) async -> ChannelResult {
        var attempts = 0
        var bound = false
        var bindingAttempted = false
        var lastFailure = NavigationFailure.timedOut

        return await withTaskGroup(of: ActuationEvent.self) { group in
            group.addTask {
                .completion(await actuation.completion())
            }
            for deadline in verificationDeadlinesMillis.dropFirst() {
                group.addTask {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(deadline) * 1_000_000)
                    } catch {
                        return .deadline(-1)
                    }
                    return .deadline(deadline)
                }
            }

            // t=0 is a real check, not a sleep. Only verifier-grade token
            // equality can succeed; "the right app is already front" is not
            // enough when another window of that app may be active.
            attempts += 1
            if await verifyOnce(
                fingerprint: fingerprint, bound: &bound,
                bindingAttempted: &bindingAttempted,
                lastFailure: &lastFailure, mayBind: false)
            {
                group.cancelAll()
                actuation.cancel()
                return .verified(attempts: attempts, verificationMillis: 0)
            }

            while let event = await group.next() {
                guard isCurrent(attemptID) else {
                    group.cancelAll()
                    actuation.cancel()
                    return .cancelled
                }
                switch event {
                case .completion(.failure(let failure)):
                    group.cancelAll()
                    actuation.cancel()
                    return .failed(failure, attempts: attempts)
                case .completion(.success(let evidence)):
                    if evidence.windowVerified {
                        group.cancelAll()
                        return .verified(
                            attempts: attempts,
                            verificationMillis: max(
                                0,
                                Int(
                                    hooks.now().timeIntervalSince(channelStartedAt) * 1_000)))
                    }
                case .deadline(let deadline):
                    guard deadline >= 0 else { continue }
                    attempts += 1
                    if await verifyOnce(
                        fingerprint: fingerprint, bound: &bound,
                        bindingAttempted: &bindingAttempted,
                        lastFailure: &lastFailure, mayBind: true)
                    {
                        group.cancelAll()
                        actuation.cancel()
                        return .verified(
                            attempts: attempts,
                            verificationMillis: deadline)
                    }
                    if deadline == verificationDeadlinesMillis.last {
                        group.cancelAll()
                        actuation.cancel()
                        return .unverified(lastFailure, attempts: attempts)
                    }
                }
            }
            return .unverified(lastFailure, attempts: attempts)
        }
    }

    private func verifyOnce(
        fingerprint: WindowFingerprint,
        bound: inout Bool,
        bindingAttempted: inout Bool,
        lastFailure: inout NavigationFailure,
        mayBind: Bool
    ) async -> Bool {
        let observed = await hooks.observeFrontmost()
        let outcome = NavigationVerifier.verify(
            target: fingerprint,
            observedFrontmostBundleID: observed.bundleID,
            observedFocusedWindowToken: observed.focusedWindowToken)
        switch outcome {
        case .verified:
            return true
        case .failed(let failure):
            if mayBind && !bindingAttempted {
                bindingAttempted = true
                bound = await hooks.bindTarget(fingerprint)
                if bound {
                    let rebound = await hooks.observeFrontmost()
                    if case .verified = NavigationVerifier.verify(
                        target: fingerprint,
                        observedFrontmostBundleID: rebound.bundleID,
                        observedFocusedWindowToken: rebound.focusedWindowToken)
                    {
                        return true
                    }
                }
            }
            lastFailure =
                !bound && failure == .wrongWindowInFront
                ? .unverifiable : failure
            return false
        }
    }

    private func refuse(
        _ storageKey: String, _ reason: RefuseReason, host: String?, since: Date,
        attemptID: UUID
    ) {
        guard isCurrent(attemptID) else { return }
        let family = host.flatMap { HostCatalog.profile(bundleID: $0)?.family }
        // Ambiguity is resolved by a pick, and a pick needs Accessibility.
        // Without it, the permission is the remedy, not a chooser.
        let shown: RefuseReason =
            reason == .ambiguous && !hooks.isTrusted()
            ? .unavailable(.axDenied) : reason
        let feedback = Self.feedback(for: shown, storageKey: storageKey, family: family)
        deliver(feedback, storageKey: storageKey)
        hooks.offerAcknowledge(storageKey)
        record(
            .refused, Self.failureClass(for: reason),
            host: host, since: since, attempts: 0,
            attemptID: attemptID,
            selectedRemedy: feedback.primary?.telemetryIdentifier)
    }

    /// Shows remedy feedback, offering "Als gesehen markieren" only when it
    /// would change something. Otherwise the slot falls back to a retry, or
    /// stays empty when retry is already the primary action.
    private func deliver(_ feedback: NavigationFeedback, storageKey: String) {
        hooks.feedback(
            Self.withoutUnavailableAcknowledge(
                feedback, canAcknowledge: hooks.canAcknowledge(storageKey),
                storageKey: storageKey))
    }

    static func withoutUnavailableAcknowledge(
        _ feedback: NavigationFeedback, canAcknowledge: Bool, storageKey: String
    ) -> NavigationFeedback {
        guard !canAcknowledge else { return feedback }
        var adjusted = feedback
        if case .acknowledge? = adjusted.secondary {
            adjusted.secondary =
                adjusted.primary == .retry(storageKey: storageKey)
                ? nil
                : .retry(storageKey: storageKey)
        }
        if case .acknowledge? = adjusted.primary {
            adjusted.primary = adjusted.secondary
            adjusted.secondary = nil
        }
        return adjusted
    }

    private func record(
        _ kind: NavigationOutcomeKind, _ failureClass: NavigationFailureClass,
        host: String?, channel: NavigationChannelID? = nil, since: Date,
        attempts: Int, apiErrorCode: Int32 = 0,
        attemptID: UUID,
        commandStartMillis: Int? = nil,
        verificationMillis: Int? = nil,
        fallbackCount: Int? = nil,
        selectedRemedy: String? = nil
    ) {
        guard isCurrent(attemptID) else { return }
        hooks.recordOutcome(
            NavigationOutcomeRecord(
                at: hooks.now(),
                host: host ?? "unknown",
                channel: channel?.rawValue ?? "none",
                outcome: kind,
                failureClass: failureClass,
                apiErrorCode: apiErrorCode,
                latencyMillis: Int((hooks.now().timeIntervalSince(since) * 1000).rounded()),
                attempts: attempts,
                attemptID: attemptID,
                commandStartMillis: commandStartMillis,
                verificationMillis: verificationMillis,
                fallbackCount: fallbackCount,
                selectedRemedy: selectedRemedy))
    }

    private func isCurrent(_ attemptID: UUID) -> Bool {
        !Task.isCancelled && latestAttemptID == attemptID
    }

    /// Ends whatever a previous click started. Idempotent: `NavigationActuation`
    /// cancellation is safe to call more than once, and the entry is cleared so
    /// a finished attempt cannot be cancelled twice.
    private func supersedeActiveActuation() {
        guard let active = activeActuation else { return }
        activeActuation = nil
        active.actuation.cancel()
    }

    /// Registers the actuation this attempt is waiting on. Only the current
    /// attempt may register: a superseded one must not become cancellable
    /// again and thereby take the newer attempt's actuation down with it.
    private func track(_ actuation: NavigationActuation, for attemptID: UUID) {
        guard isCurrent(attemptID) else { return }
        activeActuation = (attemptID, actuation)
    }

    private func untrack(_ attemptID: UUID) {
        guard activeActuation?.id == attemptID else { return }
        activeActuation = nil
    }

    // MARK: German user-facing reasons

    private static func shouldRefresh(_ reason: RefuseReason) -> Bool {
        switch reason {
        case .ambiguous, .unbound, .stale, .notFresh, .noResolution,
            .unavailable(.axDenied):
            return true
        case .unavailable(.timedOut), .unavailable(.adapterMissing):
            return false
        }
    }

    static func feedback(
        for reason: RefuseReason, storageKey: String, family: HostFamily? = nil
    ) -> NavigationFeedback {
        let cause = failureClass(for: reason)
        switch reason {
        case .unavailable(.axDenied):
            return NavigationFeedback(
                message: message(for: reason),
                cause: cause,
                primary: .requestAccessibility(storageKey: storageKey),
                secondary: .openAccessibilitySettings(storageKey: storageKey))
        case .ambiguous:
            // More than one window fits. The user picks; nothing is raised
            // until they do.
            return NavigationFeedback(
                message: message(for: reason),
                cause: cause,
                primary: .selectWindowManually(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        case .unbound, .noResolution:
            // A new editor window is only a remedy for an editor. A terminal
            // or an unknown host gets manual selection instead.
            let primary: NavigationRemedy =
                family == .vsCodeFamily
                ? .openInNewWindow(storageKey: storageKey)
                : .selectWindowManually(storageKey: storageKey)
            return NavigationFeedback(
                message: message(for: reason),
                cause: cause,
                primary: primary,
                secondary: .acknowledge(storageKey: storageKey))
        case .unavailable(.adapterMissing):
            return NavigationFeedback(
                message: message(for: reason),
                cause: cause,
                primary: .acknowledge(storageKey: storageKey),
                secondary: nil)
        default:
            return NavigationFeedback(
                message: message(for: reason),
                cause: cause,
                primary: .retry(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        }
    }

    /// Feedback shown when "Fenster auswählen" has no candidate windows to
    /// offer (e.g. an unsupported host such as cmux, JetBrains, kitty, WezTerm,
    /// Alacritty, Claude Desktop, or Codex app, or a closed window). Keeps the
    /// panel open with a clear explanation instead of hiding it silently (C7).
    public static func manualSelectionUnavailableFeedback(
        storageKey: String,
        hostDisplayName: String? = nil,
        canAcknowledge: Bool
    ) -> NavigationFeedback {
        let message: String
        if let hostDisplayName, !hostDisplayName.isEmpty {
            message = "Kein Sprungziel in \(hostDisplayName) – bitte direkt wechseln"
        } else {
            message = "Kein Fenster zum Auswählen – bitte direkt wechseln"
        }
        return withoutUnavailableAcknowledge(
            NavigationFeedback(
                message: message,
                cause: .unbound,
                primary: .acknowledge(storageKey: storageKey),
                secondary: nil),
            canAcknowledge: canAcknowledge,
            storageKey: storageKey)
    }

    static func feedback(
        for failure: NavigationFailure, storageKey: String,
        family: HostFamily? = nil
    ) -> NavigationFeedback {
        let cause = failureClass(for: failure)
        switch failure {
        case .targetNotOpen where family != nil && family != .vsCodeFamily:
            // "Open in a new window" is an editor action. A Terminal tab
            // that is gone cannot be reopened from here.
            return NavigationFeedback(
                message: message(for: failure),
                cause: cause,
                primary: .selectWindowManually(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        case .targetNotOpen:
            return NavigationFeedback(
                message: message(for: failure),
                cause: cause,
                primary: .openInNewWindow(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        // `frontmostUnreadable` falls to the retry default: nothing says the
        // app is in front, so a manual window pick has no basis yet, and a
        // second read is the cheapest way to get one. `menuUnreadable` falls
        // there too: the menu may read whole on the next try.
        case .unverifiable, .wrongWindowInFront:
            return NavigationFeedback(
                message: message(for: failure),
                cause: cause,
                primary: .selectWindowManually(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        default:
            return NavigationFeedback(
                message: message(for: failure),
                cause: cause,
                primary: .retry(storageKey: storageKey),
                secondary: .acknowledge(storageKey: storageKey))
        }
    }

    static func message(for reason: RefuseReason) -> String {
        switch reason {
        case .ambiguous: return "Mehrere Fenster passen – Projektzuordnung nicht eindeutig"
        case .unbound, .noResolution: return "Kein passendes Fenster gefunden"
        case .stale, .notFresh: return "Fensterzuordnung veraltet"
        case .unavailable(.axDenied): return "Bedienungshilfen nicht erteilt"
        case .unavailable(.timedOut): return "Fensterabfrage zu langsam"
        // Not the same problem as "no window matched": this app has no jump
        // path at all, which the user can only fix by installing one.
        case .unavailable(.adapterMissing): return "Für diese App gibt es keinen Sprungweg"
        }
    }

    /// One message per cause. These four used to collapse into a single
    /// "Fenster reagiert nicht", which told the user nothing about whether to
    /// retry, grant a permission or give up.
    static func message(for failure: NavigationFailure) -> String {
        switch failure {
        case .appGone: return "Die Ziel-App läuft nicht mehr"
        case .raiseFailed: return "Aktivierung abgelehnt"
        case .wrongAppInFront: return "Die falsche App kam nach vorn"
        case .wrongWindowInFront: return "Falsches Fenster im Vordergrund"
        case .timedOut: return "Fenster reagiert nicht"
        // Not a failure of the jump, a limit of what can be proved. The
        // verifier observed the target app in front; this host just will not
        // say which of its windows is. Only valid when the app was observed.
        case .unverifiable: return "Sprung nicht bestätigt – App ist im Vordergrund"
        // Nothing was observed in front at all, so the message must not claim
        // the app is there.
        case .frontmostUnreadable: return "Sprung nicht bestätigt – Vordergrund nicht lesbar"
        // The menu walk missed items, so no item was pressed. Not "Aktivierung
        // abgelehnt": nothing refused, the menu could not be read whole.
        case .menuUnreadable: return "Fenstermenü nicht vollständig lesbar"
        // The destination is gone, not broken. Saying "Aktivierung abgelehnt"
        // here would send the user to the permission settings for nothing.
        case .targetNotOpen: return "Kein Fenster mit diesem Projekt offen"
        case .cancelled: return "Sprung abgebrochen"
        }
    }

    static func failureClass(for reason: RefuseReason) -> NavigationFailureClass {
        switch reason {
        case .ambiguous: return .ambiguous
        case .unbound: return .unbound
        case .stale: return .staleBinding
        case .notFresh: return .notFresh
        case .noResolution: return .noResolution
        case .unavailable(.axDenied): return .accessibilityDenied
        case .unavailable(.timedOut): return .lookupTooSlow
        case .unavailable(.adapterMissing): return .adapterMissing
        }
    }

    static func navigationFailure(for failure: NavigationChannelFailure) -> NavigationFailure {
        switch failure {
        case .appGone: return .appGone
        case .targetNotOpen: return .targetNotOpen
        case .permissionDenied, .unavailable, .commandFailed, .apiError: return .raiseFailed
        // Nothing was raised. The feedback names the ambiguity on its own
        // (`ambiguousWindowFeedback`); this is only the fallback reason.
        case .ambiguousWindow: return .raiseFailed
        // Same pattern: `Self.feedback(for: .stale)` names it on its own.
        case .staleBinding: return .raiseFailed
        case .menuUnreadable: return .menuUnreadable
        case .timedOut: return .timedOut
        case .cancelled: return .cancelled
        }
    }

    /// Per-channel wording. A denied Automation grant is not the same problem
    /// as a denied Accessibility grant, and saying "Aktivierung abgelehnt" for
    /// it would send the user looking in the wrong place.
    static func failureClass(
        for failure: NavigationChannelFailure,
        channel: NavigationChannelID
    ) -> NavigationFailureClass {
        if case .permissionDenied = failure, channel == .appleScriptTerminal {
            return .automationDenied
        }
        return failureClass(for: failure)
    }

    static func failureClass(for failure: NavigationChannelFailure) -> NavigationFailureClass {
        switch failure {
        case .unavailable: return .channelUnavailable
        case .targetNotOpen: return .unbound
        case .permissionDenied: return .accessibilityDenied
        case .commandFailed, .apiError: return .raiseFailed
        // The existing persisted class: no new raw value for older builds to
        // choke on.
        case .ambiguousWindow: return .ambiguous
        // The existing persisted class the planner's `.stale` refusal uses.
        case .staleBinding: return .staleBinding
        // Nothing proved which item is the target, the same verdict as a host
        // that hides its windows. The existing class: no new raw value.
        case .menuUnreadable: return .unverifiable
        case .appGone: return .appGone
        case .timedOut: return .verificationTimedOut
        // No persisted class of its own: a new raw value would make older
        // builds fail to decode, and then drop, the whole outcome log.
        case .cancelled: return .raiseFailed
        }
    }

    /// The raw platform code, so a systematic API failure stays diagnosable.
    static func apiErrorCode(for failure: NavigationChannelFailure) -> Int32 {
        if case .apiError(let code) = failure { return code }
        return 0
    }

    static func failureClass(for failure: NavigationFailure) -> NavigationFailureClass {
        switch failure {
        case .appGone: return .appGone
        case .raiseFailed: return .raiseFailed
        case .wrongAppInFront: return .wrongAppInFront
        case .wrongWindowInFront: return .wrongWindowInFront
        case .timedOut: return .verificationTimedOut
        case .unverifiable: return .unverifiable
        // In-memory precision only; the persisted class stays `unverifiable`.
        case .frontmostUnreadable: return .unverifiable
        case .menuUnreadable: return .unverifiable
        case .targetNotOpen: return .unbound
        // See `failureClass(for: NavigationChannelFailure)`.
        case .cancelled: return .raiseFailed
        }
    }
}
