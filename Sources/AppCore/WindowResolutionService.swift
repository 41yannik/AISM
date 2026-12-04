import Foundation
import Combine
import DomainCore
import CorrelationCore
import AdapterCore

/// What the service needs to know about one visible session.
public struct SessionContext: Equatable, Sendable {
    public var identity: SessionIdentity
    public var cwd: String?
    public var workspaceRoot: String?
    public var tty: String?
    /// Host family classification captured by the relay (for example
    /// `vsCodeFamily`). Permission-free discovery uses it to avoid considering
    /// unrelated host applications.
    public var hostProgram: String?
    public var processTree: [Int32]
    /// Recorded at hook time. Carries the identity a window title cannot.
    public var hostWindowToken: String?
    /// Existed in `MetadataEvidence` all along but was never passed here.
    public var parentPID: Int32?
    /// Whether liveness is presently verified, not merely not-terminal.
    public var isLive: Bool

    public init(
        identity: SessionIdentity, cwd: String?, workspaceRoot: String? = nil,
        tty: String? = nil, processTree: [Int32],
        hostWindowToken: String? = nil, parentPID: Int32? = nil,
        hostProgram: String? = nil, isLive: Bool
    ) {
        self.identity = identity
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.hostProgram = hostProgram
        self.processTree = processTree
        self.hostWindowToken = hostWindowToken
        self.parentPID = parentPID
        self.isLive = isLive
    }
}

/// What the manual window chooser may show about one window: its folder name
/// (never a title or path) and its position in the window-server order, which
/// numbers windows that share a folder name front to back. In memory only.
public struct WindowLabel: Equatable, Sendable {
    public var name: String?
    public var order: Int

    public init(name: String?, order: Int) {
        self.name = name
        self.order = order
    }
}

public struct HostStatusLine: Equatable, Sendable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

private struct ResolutionSnapshot: Sendable {
    var resolutions: [String: WindowResolution]
    var hostLines: [HostStatusLine]
    /// Folder label per window token, for the manual window chooser.
    var windowLabels: [WindowToken: WindowLabel] = [:]
}

/// Serial worker for synchronous AX calls. Its actor executor keeps scans off
/// the MainActor and prevents multiple host traversals from running at once.
private actor AXResolutionWorker {
    private let adapters: @Sendable () -> [any HostWindowAdapter]
    private let permissionFreeWindows: @Sendable () -> [PermissionFreeWindowInventory]
    private let isTrusted: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private let budget: AXBudget

    init(
        adapters: @escaping @Sendable () -> [any HostWindowAdapter],
        permissionFreeWindows:
            @escaping @Sendable () -> [PermissionFreeWindowInventory],
        isTrusted: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> Date,
        budget: AXBudget
    ) {
        self.adapters = adapters
        self.permissionFreeWindows = permissionFreeWindows
        self.isTrusted = isTrusted
        self.now = now
        self.budget = budget
    }

    func resolve(sessions: [SessionContext]) -> ResolutionSnapshot? {
        guard !Task.isCancelled else { return nil }
        let timestamp = now()
        let active = adapters()
        let hostLines = active.map(Self.hostStatus)
        let trusted = isTrusted()
        let freeInventories = permissionFreeWindows()
        let knownDescriptors = active.map(\.descriptor) + freeInventories.map(\.host)
        var built = freeInventories.flatMap { inventory in
            inventory.windows.map {
                WindowCandidateBuilder.build(
                    $0, host: inventory.host, now: timestamp)
            }
        }
        var axBuilt: [BuiltCandidate] = []
        var failures: [AXFailure] = []
        for adapter in active where trusted {
            guard !Task.isCancelled else { return nil }
            // Enumeration is the only hard requirement: without a window list
            // there is nothing to correlate against.
            //
            // This used to also demand `raiseWindow` and `observeFocus`, which
            // the conservative capability set for an unknown host version does
            // not contain. The effect was that an untabled host silently
            // produced zero candidates while claiming to "degrade" instead of
            // disappear. Missing focus observation now degrades verification
            // (candidates carry `isFocused: false`, so freshFocus never scores)
            // rather than deleting the host from the run.
            guard adapter.capabilities.contains(CapabilityDetection.requiredForResolution) else {
                failures.append(.noValue)
                continue
            }
            switch adapter.enumerateWindows(budget: budget) {
            case .success(let windows):
                axBuilt.append(
                    contentsOf: windows.map {
                        WindowCandidateBuilder.build($0, host: adapter.descriptor, now: timestamp)
                    })
            case .failure(let failure):
                failures.append(failure)
            }
        }

        built = Self.mergeDuplicates(built + Self.withoutConflictingTokens(axBuilt))
        // Folder names only (never a title or path), kept in memory for the
        // chooser that resolves an ambiguous match by an explicit pick.
        var windowLabels: [WindowToken: WindowLabel] = [:]
        for (order, item) in built.enumerated() {
            let name = item.candidate.projectName.flatMap { $0.isEmpty ? nil : $0 }
            windowLabels[item.candidate.fingerprint.windowToken] = WindowLabel(
                name: name, order: order)
        }

        if built.isEmpty, !trusted {
            return ResolutionSnapshot(
                resolutions: Dictionary(
                    uniqueKeysWithValues: sessions.map {
                        (
                            $0.identity.key.storageKey,
                            WindowResolution.unavailable(reason: .axDenied)
                        )
                    }),
                hostLines: hostLines)
        }
        if built.isEmpty, !failures.isEmpty {
            let reason = Self.availability(for: failures)
            return ResolutionSnapshot(
                resolutions: Dictionary(
                    uniqueKeysWithValues: sessions.map {
                        ($0.identity.key.storageKey, WindowResolution.unavailable(reason: reason))
                    }),
                hostLines: hostLines)
        }

        var next: [String: WindowResolution] = [:]
        for session in sessions {
            guard !Task.isCancelled else { return nil }
            let enriched = WindowCandidateBuilder.enrich(
                built,
                sessionProcess: session.identity.process,
                sessionProcessTree: session.processTree)
            var input = CorrelationInput(
                session: session.identity,
                cwd: session.cwd,
                tty: session.tty,
                candidates: enriched,
                now: timestamp)
            input.expectedHostBundleIDs = Self.expectedHosts(
                for: session.hostProgram,
                descriptors: knownDescriptors)
            input.workspaceRoot = session.workspaceRoot
            input.hostWindowToken = session.hostWindowToken
            var resolution = CorrelationScorer.resolve(input)
            // Free discovery ran, but could not prove an exact target. AX is
            // the next meaningful channel; expose that recovery instead of
            // pretending no window information exists.
            if !trusted {
                if case .unique = resolution {
                    // Permission-free match is sufficient.
                } else {
                    resolution = .unavailable(reason: .axDenied)
                }
            }
            if !failures.isEmpty,
                case .unique(_, _, let reasons) = resolution,
                !reasons.contains(where: Self.isStrongDirectMatch)
            {
                next[session.identity.key.storageKey] = .unavailable(
                    reason: Self.availability(for: failures))
            } else {
                next[session.identity.key.storageKey] = resolution
            }
        }
        return ResolutionSnapshot(
            resolutions: next, hostLines: hostLines, windowLabels: windowLabels)
    }

    /// AX facts must map one-to-one onto window tokens. When the registry hands
    /// the same token to two AX windows (a same-named sibling opened between
    /// scans and was reconciled by folder name), nobody can say which of them
    /// the token means. None of them may then enrich that token: merging would
    /// move one window's workspace path or focus onto the other. The
    /// permission-free copy, if any, stays as the only candidate.
    static func withoutConflictingTokens(_ ax: [BuiltCandidate]) -> [BuiltCandidate] {
        var counts: [String: Int] = [:]
        for item in ax {
            counts[item.candidate.fingerprint.windowToken.rawValue, default: 0] += 1
        }
        return ax.filter {
            counts[$0.candidate.fingerprint.windowToken.rawValue] == 1
        }
    }

    /// Folds candidates that describe the same process-local window token
    /// into one, field by field. Permission-free copies come first and AX
    /// copies later; the later copy's facts win, and a nil field is filled
    /// from the earlier copy instead of being lost. Last-wins used to drop the
    /// project name and workspace path the WindowServer copy carried whenever
    /// the AX copy lacked them, which turned a 70-point match into a 40/40 tie.
    /// Order of first appearance is kept so the result stays deterministic.
    static func mergeDuplicates(_ built: [BuiltCandidate]) -> [BuiltCandidate] {
        var order: [String] = []
        var byToken: [String: BuiltCandidate] = [:]
        for item in built {
            let key = item.candidate.fingerprint.windowToken.rawValue
            guard let earlier = byToken[key] else {
                order.append(key)
                byToken[key] = item
                continue
            }
            byToken[key] = merge(earlier: earlier, later: item)
        }
        return order.compactMap { byToken[$0] }
    }

    private static func merge(
        earlier: BuiltCandidate, later: BuiltCandidate
    ) -> BuiltCandidate {
        var merged = later
        var candidate = later.candidate
        let old = earlier.candidate
        candidate.fingerprint.hostPID =
            candidate.fingerprint.hostPID
            ?? old.fingerprint.hostPID
        candidate.fingerprint.workspaceToken =
            candidate.fingerprint.workspaceToken
            ?? old.fingerprint.workspaceToken
        candidate.processIdentity = candidate.processIdentity ?? old.processIdentity
        candidate.workspaceRoot = candidate.workspaceRoot ?? old.workspaceRoot
        candidate.cwd = candidate.cwd ?? old.cwd
        candidate.projectName = candidate.projectName ?? old.projectName
        candidate.sessionID = candidate.sessionID ?? old.sessionID
        candidate.windowLocatorToken =
            candidate.windowLocatorToken
            ?? old.windowLocatorToken
        candidate.tty = candidate.tty ?? old.tty
        candidate.hasFreshFocus = candidate.hasFreshFocus || old.hasFreshFocus
        merged.candidate = candidate
        return merged
    }

    static func expectedHosts(
        for hostProgram: String?,
        descriptors: [HostDescriptor] = []
    ) -> [String]? {
        var all = Set(HostCatalog.allBundleIDs)
        for descriptor in descriptors {
            all.insert(descriptor.bundleID)
        }
        guard let hostProgram = hostProgram?.trimmingCharacters(in: .whitespacesAndNewlines),
            !hostProgram.isEmpty
        else {
            return all.sorted()
        }
        if let family = HostFamily(rawValue: hostProgram) {
            var familyIDs = Set(
                HostCatalog.profiles
                    .filter { $0.family == family }
                    .flatMap(\.bundleIDs))
            for descriptor in descriptors where descriptor.family == family {
                familyIDs.insert(descriptor.bundleID)
            }
            return familyIDs.sorted()
        }
        switch hostProgram.lowercased() {
        case "appleterminal", "terminal":
            return HostCatalog.appleTerminal.bundleIDs
        case "vscode", "code":
            return HostCatalog.vsCode.bundleIDs
        case "cursor":
            return HostCatalog.cursor.bundleIDs
        case "antigravity", "antigravity-ide":
            return HostCatalog.antigravity.bundleIDs
        case "windsurf":
            return HostCatalog.windsurf.bundleIDs
        case "zed":
            return HostCatalog.zed.bundleIDs
        case "iterm", "iterm2":
            return HostCatalog.iterm2.bundleIDs
        case "ghostty":
            return HostCatalog.ghostty.bundleIDs
        case "warp":
            return HostCatalog.warp.bundleIDs
        default:
            // Multiplexers or uncataloged terminal emulators (e.g. tmux, wezterm,
            // kitty, alacritty) run inside arbitrary macOS terminal hosts and
            // must not disqualify the enclosing host window.
            return nil
        }
    }

    private static func availability(for failures: [AXFailure]) -> AvailabilityReason {
        if failures.contains(.notTrusted) { return .axDenied }
        if failures.contains(.timedOut)
            || failures.contains(where: {
                if case .apiError = $0 { return true }
                return false
            })
        {
            return .timedOut
        }
        return .adapterMissing
    }

    private static func isStrongDirectMatch(_ reason: MatchReason) -> Bool {
        reason == .sessionIDMatch
            || reason == .windowLocatorMatch
            || reason == .ttyMatch
            || reason == .processIdentityMatch
            || reason == .ancestorMatch
    }

    private static func hostStatus(_ adapter: any HostWindowAdapter) -> HostStatusLine {
        let descriptor = adapter.descriptor
        let name = descriptor.displayName
        let version = descriptor.detectedVersion ?? "unbekannte Version"
        let degraded = CapabilityDetection.degradedFeatures(for: descriptor)
        let suffix = degraded.isEmpty ? "" : ", eingeschränkt: \(degraded.joined(separator: ", "))"
        return HostStatusLine(label: "Host \(name)", value: "\(version)\(suffix)")
    }
}

/// MainActor-owned live projection. AX capture runs in AXResolutionWorker;
/// only a complete snapshot from the newest generation is published here.
@MainActor
public final class WindowResolutionService: ObservableObject {
    @Published public private(set) var resolutions: [String: WindowResolution] = [:]
    @Published public private(set) var hostLines: [HostStatusLine] = []
    /// Folder label per window token from the newest snapshot. In memory
    /// only; the chooser shows these instead of window titles.
    public private(set) var windowLabels: [WindowToken: WindowLabel] = [:]

    private let worker: AXResolutionWorker
    private var generation: UInt64 = 0
    private var currentTask: Task<Void, Never>?
    private var stopped = false

    public init(
        adapters: @escaping @Sendable () -> [any HostWindowAdapter],
        permissionFreeWindows:
            @escaping @Sendable () -> [PermissionFreeWindowInventory] = { [] },
        isTrusted: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> Date = { Date() },
        budget: AXBudget = AXBudget()
    ) {
        worker = AXResolutionWorker(
            adapters: adapters,
            permissionFreeWindows: permissionFreeWindows,
            isTrusted: isTrusted,
            now: now,
            budget: budget)
    }

    public func resolution(for storageKey: String) -> WindowResolution? {
        resolutions[storageKey]
    }

    public func invalidate() {
        generation &+= 1
        currentTask?.cancel()
        currentTask = nil
        resolutions = [:]
        windowLabels = [:]
    }

    public func stop() {
        stopped = true
        invalidate()
        hostLines = []
    }

    /// Schedules a serial worker scan and returns a task that tests/callers
    /// may await. Normal UI triggers intentionally ignore the return value.
    @discardableResult
    public func resolve(sessions: [SessionContext]) -> Task<Void, Never> {
        guard !stopped else { return Task {} }
        generation &+= 1
        let requestedGeneration = generation
        currentTask?.cancel()
        let worker = self.worker
        let task = Task { [weak self] in
            let snapshot = await worker.resolve(sessions: sessions)
            guard !Task.isCancelled,
                let self,
                !self.stopped,
                self.generation == requestedGeneration,
                let snapshot
            else { return }
            self.windowLabels = snapshot.windowLabels
            self.resolutions = snapshot.resolutions
            self.hostLines = snapshot.hostLines
        }
        currentTask = task
        return task
    }
}
