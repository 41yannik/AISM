import ApplicationServices
import CoreGraphics
import Foundation
import DomainCore

/// Keeps raw AX references inside AccessibilityKit and exposes only opaque,
/// process-local value tokens to the rest of the app.
final class AXWindowRegistry: @unchecked Sendable {
    static let shared = AXWindowRegistry()

    private struct Entry {
        var pid: pid_t
        /// Stable identity from the window server. Unlike a title this
        /// distinguishes two editor windows that happen to display the same
        /// project label and lets verification observe the topmost window
        /// without Accessibility.
        var windowNumber: CGWindowID?
        /// Raw title is volatile and remains process-local. It is needed only
        /// to select the host's exact Window-menu item when Chromium refuses
        /// `kAXRaiseAction`.
        var title: String?
        /// Either a live AX element, or a window the window server showed us
        /// that Accessibility has not exposed yet. Chromium hosts only build
        /// their tree once activated, so their tokens start out deferred and
        /// are resolved by title during the raise, after activation.
        var reference: Reference

        enum Reference {
            case element(AXUIElement)
            case deferredTitle(String)
        }

        var element: AXUIElement? {
            if case .element(let value) = reference { return value }
            return nil
        }

        var deferredTitle: String? {
            if case .deferredTitle(let value) = reference { return value }
            return nil
        }
    }

    private let lock = NSLock()
    private var entries: [WindowToken: Entry] = [:]

    func token(
        for element: AXUIElement,
        pid: pid_t,
        title: String? = nil
    ) -> WindowToken {
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries.first(where: {
            guard $0.value.pid == pid, let known = $0.value.element else { return false }
            return CFEqual(known, element)
        }) {
            // A pure AX window keeps its token across renames, but the menu
            // route must use its current title instead of a previous sibling's.
            if existing.value.windowNumber == nil {
                var refreshed = existing.value
                refreshed.title = title
                entries[existing.key] = refreshed
            }
            return existing.key
        }
        // Reconcile an AX element with a WindowServer candidate only when its
        // full title is unique in that process. This makes the permission-free
        // target token equal the later focused AX token without confusing two
        // identically titled worktrees.
        if let title {
            let projectName = HostAdapters.electronProjectName(from: title)
            let titleIsBare = HostAdapters.isBareElectronWorkspaceTitle(title)
            let matches = entries.filter {
                guard $0.value.pid == pid,
                    $0.value.windowNumber != nil,
                    let candidateTitle = $0.value.title
                else {
                    return false
                }
                if candidateTitle == title { return true }
                guard let projectName,
                    titleIsBare || HostAdapters.isBareElectronWorkspaceTitle(candidateTitle)
                else {
                    return false
                }
                return HostAdapters.electronProjectName(
                    from: candidateTitle) == projectName
            }
            // Bound siblings still count towards title ambiguity. Excluding
            // them would make an otherwise ambiguous deferred row look unique.
            if matches.count == 1, let matched = matches.first, matched.value.element == nil {
                var entry = matched.value
                entry.reference = .element(element)
                entries[matched.key] = entry
                return matched.key
            }
        }
        let token = WindowToken(rawValue: UUID().uuidString.lowercased())
        entries[token] = Entry(
            pid: pid, windowNumber: nil, title: title,
            reference: .element(element))
        return token
    }

    /// A window seen through the window server. Same title and process means
    /// the same token, so a candidate keeps its identity across scans.
    func deferredToken(
        pid: pid_t,
        title: String,
        windowNumber: CGWindowID? = nil
    ) -> WindowToken {
        lock.lock()
        defer { lock.unlock() }
        if let existing = entries.first(where: {
            guard $0.value.pid == pid else { return false }
            if let windowNumber {
                return $0.value.windowNumber == windowNumber
            }
            return $0.value.deferredTitle == title
        }) {
            var refreshed = existing.value
            refreshed.title = title
            if refreshed.element == nil {
                refreshed.reference = .deferredTitle(title)
            }
            entries[existing.key] = refreshed
            return existing.key
        }
        let token = WindowToken(rawValue: UUID().uuidString.lowercased())
        entries[token] = Entry(
            pid: pid,
            windowNumber: windowNumber,
            title: title,
            reference: .deferredTitle(title))
        return token
    }

    /// Whether WindowServer-numbered entries exist for `pid`. Hosts that never
    /// register one (Apple Terminal) are addressed through AX only.
    func hasWindowNumberEntries(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries.contains { $0.value.pid == pid && $0.value.windowNumber != nil }
    }

    func token(pid: pid_t, windowNumber: CGWindowID) -> WindowToken? {
        lock.lock()
        defer { lock.unlock() }
        return entries.first {
            $0.value.pid == pid && $0.value.windowNumber == windowNumber
        }?.key
    }

    func deferredTitle(for token: WindowToken, pid: pid_t) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[token], entry.pid == pid else { return nil }
        return entry.deferredTitle
    }

    /// Whether this registry can resolve the token for the process at all,
    /// either to a live element or to a title it can search for. A token that
    /// is unknown can never be raised, so activating the app for it would
    /// only bring an unrelated window forward.
    func isBound(_ token: WindowToken, pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[token], entry.pid == pid else { return false }
        return true
    }

    func windowTitle(for token: WindowToken, pid: pid_t) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[token], entry.pid == pid else { return nil }
        return entry.title
    }

    /// Upgrades a deferred token once the real element is known, so a second
    /// raise does not have to search by title again.
    func bind(_ token: WindowToken, to element: AXUIElement, pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[token], entry.pid == pid else { return }
        entries[token] = Entry(
            pid: pid,
            windowNumber: entry.windowNumber,
            title: entry.title,
            reference: .element(element))
    }

    func element(for token: WindowToken, pid: pid_t) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[token], entry.pid == pid else { return nil }
        return entry.element
    }

    /// Prunes only pure AX entries. Window-server entries are a separate
    /// inventory and must survive an AX scan that cannot see Chromium's full
    /// window set.
    func retainAX(_ tokens: Set<WindowToken>, for pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter {
            $0.value.pid != pid
                || $0.value.windowNumber != nil
                || tokens.contains($0.key)
        }
    }

    /// Prunes only window-server entries. Pure AX tokens from non-Electron
    /// hosts are unrelated and must not disappear during a Chromium scan.
    func retainWindowServer(_ tokens: Set<WindowToken>, for pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter {
            $0.value.pid != pid
                || $0.value.windowNumber == nil
                || tokens.contains($0.key)
        }
    }

    func remove(_ token: WindowToken) {
        lock.lock()
        defer { lock.unlock() }
        entries[token] = nil
    }

    func removeAll(for pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { $0.value.pid != pid }
    }

    func retainProcesses(_ activePIDs: Set<pid_t>) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { activePIDs.contains($0.value.pid) }
    }

    /// Prunes pure AX entries across every process and keeps the window-server
    /// inventory. This is the right answer to missing AX trust: those entries
    /// were obtained without any permission, so losing trust says nothing about
    /// them. Dropping them would take down the very navigation path that is
    /// meant to keep working without Accessibility.
    func removeAXEntries() {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { $0.value.windowNumber != nil }
    }

    /// Drops everything, including the permission-free window-server entries.
    /// Reserved for a genuine reset; a missing permission is not one, because
    /// an empty inventory would be mistaken for "no windows exist".
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll(keepingCapacity: false)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}
