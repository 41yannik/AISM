import AppKit
import CoreGraphics
import Foundation
import AdapterCore
import DomainCore

/// Window facts for Electron hosts, read without Accessibility.
///
/// Chromium builds its accessibility tree only on request, and measurement on
/// the reference machine showed that the documented switch alone is not enough:
/// with `AXManualAccessibility` set and three seconds of waiting, VS Code still
/// reported zero windows while it was in the background. The tree appears the
/// moment the app is activated.
///
/// That is fatal for correlation, which has to know the target window *before*
/// the user clicks and must never activate anything on its own. So candidates
/// come from the window server instead, which lists title and owning process
/// for every window on every Space. Raising still goes through Accessibility:
/// activation happens first in the navigation flow, by which time the tree
/// exists and the window can be found by its title.
enum ElectronWindowSource {

    /// Keeps the WindowServer identity and enriches it with AX facts. The
    /// stable CG window number is required for permission-free focused-window
    /// verification; retaining a separate AX token for the same window would
    /// create duplicate candidates and could never compare equal afterward.
    /// Titles are compared transiently and never leave the adapter or reach
    /// diagnostics/persistence.
    ///
    /// Reconcile within the same process generation. A shared full title or
    /// project name is ambiguous even after another pair has been removed.
    /// Registry tokens can have come from title reconciliation, so token
    /// equality needs a unique title or project name as well. Ambiguous AX
    /// facts keep their independent tokens, with no transfer of workspace or
    /// focus to a numbered sibling.
    static func supplement(
        axFacts: [RawWindowFacts],
        with windowServerFacts: [RawWindowFacts]
    ) -> [RawWindowFacts] {
        var unmatchedAX = axFacts
        var pairs: [Int: RawWindowFacts] = [:]

        func pair(_ serverIndex: Int, _ axIndex: Int) {
            pairs[serverIndex] = unmatchedAX.remove(at: axIndex)
        }
        // Count complete original lists. A previously matched sibling must
        // not make another same-name or same-title window look unique.
        struct LabelKey: Hashable { var pid: Int32; var label: String }
        func multiplicities(_ facts: [RawWindowFacts], label: (RawWindowFacts) -> String?) -> [LabelKey: Int] {
            facts.reduce(into: [:]) { counts, fact in
                guard let value = label(fact), !value.isEmpty else { return }
                counts[LabelKey(pid: fact.pid, label: value), default: 0] += 1
            }
        }
        let serverNames = multiplicities(windowServerFacts, label: projectName(of:))
        let axNames = multiplicities(axFacts, label: projectName(of:))
        let serverTitles = multiplicities(windowServerFacts, label: { $0.title })
        let axTitles = multiplicities(axFacts, label: { $0.title })

        func sameProcess(_ lhs: RawWindowFacts, _ rhs: RawWindowFacts) -> Bool {
            lhs.pid == rhs.pid && lhs.processStartTimeMicros != nil
                && lhs.processStartTimeMicros == rhs.processStartTimeMicros
        }

        func uniqueTitle(_ fact: RawWindowFacts) -> String? {
            guard let title = fact.title else { return nil }
            let key = LabelKey(pid: fact.pid, label: title)
            return serverTitles[key] == 1 && axTitles[key] == 1 ? title : nil
        }

        func uniqueName(_ fact: RawWindowFacts) -> String? {
            guard let name = projectName(of: fact) else { return nil }
            let key = LabelKey(pid: fact.pid, label: name)
            return serverNames[key] == 1 && axNames[key] == 1 ? name : nil
        }

        for (index, serverFact) in windowServerFacts.enumerated() {
            let title = uniqueTitle(serverFact)
            let name = uniqueName(serverFact)
            if let axIndex = unmatchedAX.firstIndex(where: { ax in
                sameProcess(ax, serverFact) && ax.windowToken == serverFact.windowToken
                    && ((title != nil && ax.title == title) || (name != nil && projectName(of: ax) == name))
            }) {
                pair(index, axIndex)
            }
        }
        for (index, serverFact) in windowServerFacts.enumerated() where pairs[index] == nil {
            guard let title = uniqueTitle(serverFact),
                let axIndex = unmatchedAX.firstIndex(where: { sameProcess($0, serverFact) && $0.title == title })
            else { continue }
            pair(index, axIndex)
        }
        for (index, serverFact) in windowServerFacts.enumerated() where pairs[index] == nil {
            guard let name = uniqueName(serverFact),
                let axIndex = unmatchedAX.firstIndex(where: {
                    sameProcess($0, serverFact) && projectName(of: $0) == name
                })
            else { continue }
            pair(index, axIndex)
        }

        var result: [RawWindowFacts] = []
        for (index, serverFact) in windowServerFacts.enumerated() {
            var merged = serverFact
            if let ax = pairs[index] {
                merged.workspacePath = ax.workspacePath ?? serverFact.workspacePath
                merged.projectName = ax.projectName ?? serverFact.projectName
                merged.isFocused = ax.isFocused
            }
            result.append(merged)
        }
        // An unresolved AX fact carrying a numbered token is not an
        // independent candidate. Retaining it would let the sibling's path
        // select that same numbered identity through a duplicate row.
        let numberedTokens = Set(windowServerFacts.map(\.windowToken))
        result.append(contentsOf: unmatchedAX.filter { !numberedTokens.contains($0.windowToken) })
        return result
    }

    /// The folder label a fact names. The AX adapter strips `projectName` on
    /// an unverified host version, so the transient title is the fallback.
    private static func projectName(of fact: RawWindowFacts) -> String? {
        fact.projectName ?? HostAdapters.electronProjectName(from: fact.title)
    }

    /// Titles are read but never stored: only the workspace path derived from
    /// the trailing "… — folder" segment leaves this type, plus the title the
    /// registry needs to find the same window again during a raise.
    static func windowFacts(
        ofPID pid: pid_t,
        startTimeMicros: Int64?,
        projectNameFromTitle: (String) -> String? = { _ in nil },
        workspaceFromTitle: (String) -> String?,
        registry: AXWindowRegistry = .shared
    ) -> [RawWindowFacts] {
        // `.optionAll`, not `.optionOnScreenOnly`.
        //
        // A previous attempt narrowed this to on-screen windows, on the theory
        // that closed windows linger in the list. That theory was wrong on both
        // counts. The extra entries turned out to be REAL windows that AX could
        // not see; they disappeared the moment they were actually closed. And
        // `.optionOnScreenOnly` is relative to the caller's window-server
        // session: measured from a CLI process it returned ZERO windows for
        // every host while `.optionAll` returned nine, which would leave the
        // jump with no candidates at all.
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard
            let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }

        var facts: [RawWindowFacts] = []
        var tokens: Set<WindowToken> = []
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
                // Layer 0 is a normal document window; panels, sheets and the
                // status bar sit above it and are never navigation targets.
                (window[kCGWindowLayer as String] as? Int) == 0,
                let title = window[kCGWindowName as String] as? String,
                !title.isEmpty
            else { continue }

            let windowNumber = (window[kCGWindowNumber as String] as? Int)
                .map(CGWindowID.init)
            let token = registry.deferredToken(
                pid: pid,
                title: title,
                windowNumber: windowNumber)
            tokens.insert(token)
            facts.append(
                RawWindowFacts(
                    pid: pid,
                    processStartTimeMicros: startTimeMicros,
                    windowToken: token,
                    title: title,
                    workspacePath: workspaceFromTitle(title),
                    projectName: projectNameFromTitle(title),
                    // The window server does not say which window has key focus,
                    // and claiming focus we cannot observe would let a stale
                    // candidate look fresh.
                    isFocused: false))
        }
        registry.retainWindowServer(tokens, for: pid)
        return facts
    }

    /// Returns the exact topmost normal window of the already-frontmost
    /// process. `CGWindowListCopyWindowInfo` is ordered front-to-back, so the
    /// first on-screen layer-0 window is a verifier-grade identity. The
    /// registry lookup never creates a token: an unobserved window therefore
    /// cannot accidentally match a navigation target.
    static func topmostWindowNumber(ofPID pid: pid_t) -> CGWindowID? {
        let options: CGWindowListOption = [
            .optionOnScreenOnly, .excludeDesktopElements,
        ]
        guard
            let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid,
                (window[kCGWindowLayer as String] as? Int) == 0,
                let number = (window[kCGWindowNumber as String] as? Int)
                    .map(CGWindowID.init)
            else {
                continue
            }
            return number
        }
        return nil
    }

    static func focusedWindowToken(
        ofPID pid: pid_t,
        registry: AXWindowRegistry = .shared
    ) -> WindowToken? {
        topmostWindowNumber(ofPID: pid).flatMap {
            registry.token(pid: pid, windowNumber: $0)
        }
    }

    /// True when this host needs the window-server path. Every VS Code fork is
    /// Chromium, so the family answers this, not a per-product enum.
    static func isElectron(_ family: HostFamily) -> Bool {
        family == .vsCodeFamily
    }

    /// Asks Chromium to build its tree. Harmless when it already has one, and
    /// not sufficient on its own, but it is the documented request and it makes
    /// the tree appear as soon as the app is activated.
    static func requestAccessibility(pid: pid_t) {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
}
