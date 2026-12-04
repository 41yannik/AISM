import AppKit
import Foundation
import AdapterCore
import DomainCore

/// Shared AX-based adapter over one running host app. Cursor and Terminal
/// differ only in descriptor, workspace extraction and version lookup.
public final class AXHostAdapter: HostWindowAdapter, @unchecked Sendable {
    public let descriptor: HostDescriptor
    public let capabilities: HostCapabilities
    private let pids: () -> [pid_t]
    private let startTime: (pid_t) -> Int64?
    private let workspaceFallback: (RawWindowFacts) -> String?

    init(
        descriptor: HostDescriptor,
        pids: @escaping () -> [pid_t],
        startTime: @escaping (pid_t) -> Int64?,
        workspaceFallback: @escaping (RawWindowFacts) -> String?
    ) {
        self.descriptor = descriptor
        self.capabilities = CapabilityDetection.capabilities(for: descriptor)
        self.pids = pids
        self.startTime = startTime
        self.workspaceFallback = workspaceFallback
    }

    public func enumerateWindows(budget: AXBudget) -> Result<[RawWindowFacts], AXFailure> {
        let running = pids()
        guard !running.isEmpty else { return .success([]) }  // host not running: no candidates
        var all: [RawWindowFacts] = []
        var lastFailure: AXFailure?
        for pid in running {
            switch AXClient.windowFacts(ofPID: pid, startTimeMicros: startTime(pid), budget: budget) {
            case .success(let facts):
                var normalized = facts.map { fact in
                    var enriched = fact
                    if ElectronWindowSource.isElectron(descriptor.family),
                        !capabilities.contains(.readWorkspace)
                    {
                        enriched.workspacePath = nil
                    } else if enriched.workspacePath == nil {
                        enriched.workspacePath = workspaceFallback(fact)
                        if enriched.workspacePath == nil,
                            ElectronWindowSource.isElectron(descriptor.family)
                        {
                            // The host named the project but not its path.
                            enriched.projectName = HostAdapters.electronProjectName(from: fact.title)
                        }
                    }
                    if !capabilities.contains(.observeFocus) {
                        enriched.isFocused = false
                    }
                    return enriched
                }
                if ElectronWindowSource.isElectron(descriptor.family) {
                    // Chromium may publish only a subset through AX. On the
                    // reference VS Code 1.130 run AX exposed two document
                    // windows while the WindowServer exposed three. Merge AX
                    // facts into the WindowServer identities so the later
                    // permission-free focus check compares the same tokens.
                    ElectronWindowSource.requestAccessibility(pid: pid)
                    let serverFacts = ElectronWindowSource.windowFacts(
                        ofPID: pid, startTimeMicros: startTime(pid),
                        projectNameFromTitle: HostAdapters.electronProjectName(from:),
                        workspaceFromTitle: { title in
                            capabilities.contains(.readWorkspace)
                                ? workspaceFallback(
                                    RawWindowFacts(
                                        pid: pid, processStartTimeMicros: nil,
                                        windowToken: WindowToken(rawValue: ""), title: title,
                                        workspacePath: nil, isFocused: false))
                                : nil
                        })
                    normalized = ElectronWindowSource.supplement(
                        axFacts: normalized, with: serverFacts)
                }
                all.append(contentsOf: normalized)
            case .failure(let failure):
                lastFailure = failure
            }
        }
        if all.isEmpty, let lastFailure { return .failure(lastFailure) }
        return .success(all)
    }

    public func raise(windowToken: WindowToken, budget: AXBudget) -> Result<Void, AXFailure> {
        for pid in pids() {
            if case .success = AXClient.raise(windowToken: windowToken, pid: pid, budget: budget) {
                return .success(())
            }
        }
        return .failure(.noValue)
    }
}

public enum HostAdapters {

    /// Electron candidates that require no Accessibility grant. Raw titles are
    /// consumed inside WindowCandidateBuilder immediately by AppCore and never
    /// published or persisted.
    public static func permissionFreeWindowInventories()
        -> [PermissionFreeWindowInventory]
    {
        var inventories: [PermissionFreeWindowInventory] = []
        var seenBundleIDs: Set<String> = []

        func appendWindows(profile: HostProfile, bundleID: String, pids: [pid_t]) {
            let isElectron = profile.family == .vsCodeFamily
            for pid in pids {
                let descriptor = HostDescriptor(
                    profile: profile,
                    bundleID: bundleID,
                    detectedVersion: detectVersion(bundleID: bundleID))
                let facts = ElectronWindowSource.windowFacts(
                    ofPID: pid,
                    startTimeMicros: startTimeMicros(of: pid),
                    projectNameFromTitle: { title in
                        isElectron ? HostAdapters.electronProjectName(from: title) : nil
                    },
                    workspaceFromTitle: { title in
                        // Only an editor title names a folder. A terminal
                        // title is user text: two windows in one repository
                        // can both carry the path, so it must never decide a
                        // window, and the shell's own working directory comes
                        // from process ancestry instead.
                        guard isElectron else { return nil }
                        let dummy = RawWindowFacts(
                            pid: pid,
                            processStartTimeMicros: nil,
                            windowToken: WindowToken(rawValue: ""),
                            title: title,
                            workspacePath: nil,
                            isFocused: false)
                        return electronWorkspaceFallback(dummy)
                    })
                if !facts.isEmpty {
                    inventories.append(
                        PermissionFreeWindowInventory(
                            host: descriptor, windows: facts))
                }
            }
        }

        for profile in HostCatalog.profiles
        where profile.family == .vsCodeFamily || profile.family == .terminalEmulator {
            for bundleID in profile.bundleIDs {
                seenBundleIDs.insert(bundleID)
                appendWindows(
                    profile: profile, bundleID: bundleID,
                    pids: runningPIDs(bundleID: bundleID))
            }
        }
        for bundleID in discoveredForks().keys.sorted() where !seenBundleIDs.contains(bundleID) {
            guard
                let profile = HostCatalog.profile(
                    bundleID: bundleID, detectedFamily: .vsCodeFamily),
                let pids = discoveredForks()[bundleID]
            else { continue }
            appendWindows(profile: profile, bundleID: bundleID, pids: pids)
        }
        return inventories
    }

    /// Every adapter, freshly bound to the currently running host processes.
    ///
    /// Catalog-driven: a new host, or a new fork of a known one, is a row in
    /// `HostCatalog`. Untabled Electron editors are still discovered, because
    /// producing no adapter at all meant the user's editor could not be jumped
    /// to and nothing said why.
    public static func makeAll() -> [any HostWindowAdapter] {
        var byBundleID: [String: [pid_t]] = [:]
        for profile in HostCatalog.profiles {
            for bundleID in profile.bundleIDs where !runningPIDs(bundleID: bundleID).isEmpty {
                byBundleID[bundleID] = runningPIDs(bundleID: bundleID)
            }
        }
        for (bundleID, pids) in discoveredForks() where byBundleID[bundleID] == nil {
            byBundleID[bundleID] = pids
        }
        AXClient.retainRegistryProcesses(Set(byBundleID.values.flatMap { $0 }))
        // Tabled hosts first, then discovered forks, each group sorted by
        // bundle identifier so the adapter order never depends on hashing.
        return HostCatalog.profiles.flatMap { profile in
            profile.bundleIDs.sorted().compactMap { bundleID in
                byBundleID[bundleID].map { pids in
                    make(profile: profile, bundleID: bundleID, pids: { pids })
                }
            }
        }
            + byBundleID.keys.sorted().compactMap { bundleID in
                guard HostCatalog.profile(bundleID: bundleID) == nil,
                    let profile = HostCatalog.profile(
                        bundleID: bundleID, detectedFamily: .vsCodeFamily),
                    let pids = byBundleID[bundleID]
                else { return nil }
                return make(profile: profile, bundleID: bundleID, pids: { pids })
            }
    }

    /// Running Electron editors that no catalog row claims. A VS Code fork is
    /// recognisable by its bundle layout, not by its vendor.
    static func discoveredForks() -> [String: [pid_t]] {
        var result: [String: [pid_t]] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                let bundleID = app.bundleIdentifier,
                HostCatalog.profile(bundleID: bundleID) == nil,
                let url = app.bundleURL,
                isVSCodeFork(bundleURL: url)
            else { continue }
            result[bundleID, default: []].append(app.processIdentifier)
        }
        return result
    }

    /// VS Code forks all ship `Contents/Resources/app/product.json` next to a
    /// `bin/` directory holding the launcher. Both together are specific enough
    /// that a plain Electron app does not match.
    static func isVSCodeFork(bundleURL: URL) -> Bool {
        let app = bundleURL.appendingPathComponent("Contents/Resources/app")
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: app.appendingPathComponent("product.json").path)
            && FileManager.default.fileExists(
                atPath: app.appendingPathComponent("bin").path,
                isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    static func make(
        profile: HostProfile,
        bundleID: String,
        pids: @escaping () -> [pid_t]
    ) -> AXHostAdapter {
        AXHostAdapter(
            descriptor: HostDescriptor(
                profile: profile, bundleID: bundleID,
                detectedVersion: detectVersion(bundleID: bundleID)),
            pids: pids,
            startTime: startTimeMicros(of:),
            workspaceFallback: workspaceFallback(for: profile.family))
    }

    static func workspaceFallback(for family: HostFamily) -> (RawWindowFacts) -> String? {
        switch family {
        case .appleTerminal: return terminalWorkspaceFallback
        case .vsCodeFamily: return electronWorkspaceFallback
        // Same rule as the permission-free inventory: a terminal emulator's
        // title is user text and must never decide a window.
        case .terminalEmulator: return { _ in nil }
        }
    }

    static func makeCursor(
        pids: @escaping () -> [pid_t] = { runningPIDs(bundleID: KnownHosts.cursorBundleID) }
    ) -> AXHostAdapter {
        make(profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID, pids: pids)
    }

    /// Cursor is a fork of VS Code: same Electron window tree, same AXDocument,
    /// same "file — folder" title shape. Only the bundle identity differs.
    static func makeVSCode(
        pids: @escaping () -> [pid_t] = { runningPIDs(bundleID: KnownHosts.vsCodeBundleID) }
    ) -> AXHostAdapter {
        make(profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID, pids: pids)
    }

    /// The folder name an Electron editor exposes in its window title.
    ///
    /// VS Code 1.130 was observed in three shapes: a bare workspace name,
    /// "file — workspace", and "file — workspace — Visual Studio Code".
    /// AXDocument remains empty. The brand suffix is skipped and only the
    /// resulting workspace label leaves this privacy boundary.
    private static let electronTitleSuffixes: Set<String> = [
        "antigravity",
        "antigravity ide",
        "windsurf",
        "zed",
        "vscodium",
        "cursor",
        "visual studio code",
        "visual studio code - insiders",
    ]

    private static func electronNonBrandSegments(from title: String) -> [String] {
        var segments = electronTitleSegments(title)
        while let last = segments.last {
            let lowered = last.lowercased()
            if electronTitleSuffixes.contains(lowered) {
                segments.removeLast()
                continue
            }
            if lowered == "insiders",
                segments.count >= 2,
                segments[segments.count - 2].lowercased() == "visual studio code"
            {
                segments.removeLast(2)
                continue
            }
            break
        }
        return segments
    }

    static func electronProjectName(from title: String?) -> String? {
        guard let title else { return nil }
        let segments = electronNonBrandSegments(from: title)
        guard let name = segments.last, !name.isEmpty, !name.contains("/") else { return nil }
        return name
    }

    /// True when `title` carries only a bare workspace name (optionally
    /// followed by a known Electron brand suffix), without a leading file or
    /// command segment.
    static func isBareElectronWorkspaceTitle(_ title: String) -> Bool {
        let segments = electronNonBrandSegments(from: title)
        guard segments.count == 1, let only = segments.first else { return false }
        return !only.isEmpty && !only.contains("/")
    }

    /// Electron editor windows without AXDocument: use a title segment as the
    /// workspace path only when it IS a path (absolute or `~`-prefixed) that
    /// names an existing directory.
    ///
    /// A bare folder name stays a project name and is never resolved against
    /// the home directory: a window showing `~/Developer/repo` titles itself
    /// "repo" too, so `~/repo` existing proves nothing about this window.
    /// Treating it as the workspace root made a wrong window a direct match
    /// and could authorize `--reuse-window` for a folder it did not hold.
    static let electronWorkspaceFallback: (RawWindowFacts) -> String? = { fact in
        guard let title = fact.title else { return nil }
        for segment in HostAdapters.electronTitleSegments(title).reversed() {
            guard !electronTitleSuffixes.contains(segment.lowercased()) else {
                continue
            }
            let path = (segment as NSString).expandingTildeInPath
            guard path.hasPrefix("/") else { continue }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                isDirectory.boolValue
            {
                return path
            }
        }
        return nil
    }

    private static func electronTitleSegments(_ title: String) -> [String] {
        for separator in [" — ", " - "] where title.contains(separator) {
            return title.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    static func makeTerminal(
        pids: @escaping () -> [pid_t] = { runningPIDs(bundleID: KnownHosts.terminalBundleID) }
    ) -> AXHostAdapter {
        make(
            profile: HostCatalog.appleTerminal,
            bundleID: KnownHosts.terminalBundleID, pids: pids)
    }

    /// Terminal titles are user-configurable; best-effort first path-looking
    /// token, ancestry stays the primary signal.
    static let terminalWorkspaceFallback: (RawWindowFacts) -> String? = { fact in
        guard let title = fact.title else { return nil }
        for separator in [" — ", " - "] {
            for part in title.components(separatedBy: separator) {
                let candidate = (part as NSString).expandingTildeInPath
                var isDirectory: ObjCBool = false
                if candidate.hasPrefix("/"),
                    FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
                    isDirectory.boolValue
                {
                    return candidate
                }
            }
        }
        return nil
    }

    // MARK: Shared helpers

    static func runningPIDs(bundleID: String) -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .map(\.processIdentifier)
    }

    static func detectVersion(bundleID: String) -> String? {
        guard
            let app =
                NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID).first,
            let url = app.bundleURL,
            let bundle = Bundle(url: url)
        else { return nil }
        return bundle.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// Fixed-size libproc query: pid + start time.
    static func startTimeMicros(of pid: pid_t) -> Int64? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let received = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard received == expected, pid_t(info.pbi_pid) == pid else { return nil }
        return Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
    }
}
