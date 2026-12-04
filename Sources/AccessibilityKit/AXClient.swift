import ApplicationServices
import Foundation
import AdapterCore
import DomainCore

/// Public-API-only AX access. Raw AXUIElement references live in the registry;
/// callers receive process-local WindowToken values.
/// How a window is brought forward. The old sequence is retained so the
/// improvement can be MEASURED against it in the live lab instead of asserted
/// from memory.
public enum RaiseSequence: String, CaseIterable, Sendable {
    /// What shipped before: `kAXRaiseAction` and nothing else.
    case raiseOnly
    /// Raise, then declare the window main and focused.
    case raiseAndFocus
}

enum AXClient {

    static func windowFacts(
        ofPID pid: pid_t,
        startTimeMicros: Int64?,
        budget: AXBudget,
        registry: AXWindowRegistry = .shared,
        isTrusted: () -> Bool = { AXTrust.isTrusted() }
    ) -> Result<[RawWindowFacts], AXFailure> {
        guard isTrusted() else {
            registry.removeAXEntries()
            return .failure(.notTrusted)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(budget.perCall))
        var windowsRef: CFTypeRef?
        let scanDeadline = Date().addingTimeInterval(budget.perScan)
        switch AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) {
        case .success: break
        case .cannotComplete: return .failure(.timedOut)
        case .invalidUIElement:
            registry.removeAll(for: pid)
            return .failure(.appGone)
        case let error: return .failure(.apiError(error.rawValue))
        }
        guard let windows = windowsRef as? [AXUIElement] else { return .failure(.noValue) }

        let focusedWindow: AXUIElement? = {
            var focusedRef: CFTypeRef?
            guard
                AXUIElementCopyAttributeValue(
                    app, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
                let focusedRef,
                CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
            else { return nil }
            return (focusedRef as! AXUIElement)
        }()

        var facts: [RawWindowFacts] = []
        var observedTokens = Set<WindowToken>()
        for window in windows {
            // A partial set is unsafe because an omitted runner-up could turn
            // a heuristic candidate into a false unique result.
            guard !scanTimedOut(now: Date(), deadline: scanDeadline) else {
                return .failure(.timedOut)
            }
            AXUIElementSetMessagingTimeout(window, Float(budget.perCall))
            let title = stringAttribute(window, kAXTitleAttribute)
            let token = registry.token(
                for: window, pid: pid, title: title)
            observedTokens.insert(token)
            facts.append(
                RawWindowFacts(
                    pid: pid,
                    processStartTimeMicros: startTimeMicros,
                    windowToken: token,
                    title: title,
                    workspacePath: documentPath(window),
                    isFocused: focusedWindow.map { CFEqual($0, window) } ?? false))
        }
        registry.retainAX(observedTokens, for: pid)
        return .success(facts)
    }

    static func focusedWindowToken(
        ofPID pid: pid_t,
        budget: AXBudget,
        registry: AXWindowRegistry = .shared,
        isTrusted: () -> Bool = { AXTrust.isTrusted() },
        topmostWindowNumber: (pid_t) -> CGWindowID? = {
            ElectronWindowSource.topmostWindowNumber(ofPID: $0)
        }
    ) -> WindowToken? {
        // When WindowServer names a frontmost layer-0 CGWindowID for this PID
        // AND the registry knows windows by number for it, that answer is
        // authoritative: return its registered token if known, or nil if
        // unregistered (never fall back to AX folder-name reconciliation across
        // sibling windows). A host with no numbered entry (Apple Terminal) has
        // no such answer to trust, so AX focus decides.
        if registry.hasWindowNumberEntries(pid: pid), let number = topmostWindowNumber(pid) {
            return registry.token(pid: pid, windowNumber: number)
        }
        guard isTrusted() else {
            registry.removeAXEntries()
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(budget.perCall))
        var focusedRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                app, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
            let focusedRef,
            CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }
        let focused = focusedRef as! AXUIElement
        return registry.token(
            for: focused,
            pid: pid,
            title: stringAttribute(focused, kAXTitleAttribute))
    }

    static func raise(
        windowToken: WindowToken,
        pid: pid_t,
        budget: AXBudget,
        sequence: RaiseSequence = .raiseAndFocus,
        registry: AXWindowRegistry = .shared,
        isTrusted: () -> Bool = { AXTrust.isTrusted() }
    ) -> Result<Void, AXFailure> {
        guard isTrusted() else {
            registry.removeAXEntries()
            return .failure(.notTrusted)
        }
        let window: AXUIElement
        if let known = registry.element(for: windowToken, pid: pid) {
            window = known
        } else {
            switch resolveDeferred(
                windowToken, pid: pid, budget: budget, registry: registry)
            {
            case .resolved(let element): window = element
            case .unresolved(let selection):
                return .failure(selection.raiseFailure ?? .noValue)
            }
        }
        AXUIElementSetMessagingTimeout(window, Float(budget.perCall))
        // A minimised window stays minimised through raise. Clearing the
        // attribute is best effort: a host that refuses it still fails the
        // later verification instead of being reported as the right window.
        AXUIElementSetAttributeValue(
            window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        let result = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if result == .invalidUIElement {
            registry.remove(windowToken)
            return .failure(.appGone)
        }
        guard result == .success else { return .failure(.apiError(result.rawValue)) }
        if sequence == .raiseAndFocus {
            // `kAXRaiseAction` alone only orders the window inside its app. It
            // does not tell the app WHICH window is now its main and focused
            // one, so on a host with several windows the subsequent app
            // activation can still bring a different one to the front. Setting
            // both attributes is what makes the raise stick.
            //
            // Both are best effort: a host that refuses them is no worse off
            // than before, and the post-raise verification is what actually
            // decides whether the jump counted.
            AXUIElementSetAttributeValue(
                window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(
                window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        return .success(())
    }

    /// Chromium 1.130 exposes window titles to the WindowServer but rejects
    /// `kAXRaiseAction`. Its Window menu remains actionable through the public
    /// Accessibility API, so selecting the one exact title is the reliable
    /// permission-backed fallback. Two items with the same exact title refuse
    /// as `.ambiguousWindow`; the walk keeps going past folder-name hits until
    /// two exact items are proven or the menu, depth or deadline runs out. No
    /// match or more than one item without an exact duplicate refuse as
    /// `.noValue`; a walk that could not see every item refuses as
    /// `.menuUnreadable`, even with one exact match. Nothing is pressed unless
    /// the walk is complete and exactly one item qualifies. A token with no
    /// remembered title refuses as `.staleBinding`.
    ///
    /// `exactTitleOnly` is set for a window the user picked from the chooser:
    /// then only the item carrying that window's exact current title counts,
    /// with no folder-name fallback, and anything but one such item refuses.
    static func selectWindowMenuItem(
        windowToken: WindowToken,
        pid: pid_t,
        budget: AXBudget,
        registry: AXWindowRegistry = .shared,
        exactTitleOnly: Bool = false
    ) -> Result<Void, AXFailure> {
        guard AXIsProcessTrusted() else { return .failure(.notTrusted) }
        let wanted: String
        switch WindowMenuMatching.wantedTitle(
            registry.windowTitle(for: windowToken, pid: pid))
        {
        case .success(let title): wanted = title
        case .failure(let refusal): return .failure(refusal)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(budget.perCall))
        var menuBarRef: CFTypeRef?
        let menuResult = AXUIElementCopyAttributeValue(
            app, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard menuResult == .success,
            let menuBarRef,
            CFGetTypeID(menuBarRef) == AXUIElementGetTypeID()
        else {
            if menuResult == .cannotComplete { return .failure(.timedOut) }
            return .failure(.apiError(menuResult.rawValue))
        }

        let deadline = Date().addingTimeInterval(budget.perScan)
        if exactTitleOnly {
            return selectExactWindowMenuItem(
                menuBar: menuBarRef as! AXUIElement,
                wanted: wanted,
                deadline: deadline)
        }
        let projectName = HostAdapters.electronProjectName(from: wanted)
        // Matched titles stay in this call: they decide between "duplicate
        // title" and "not found" and are never logged or kept.
        let walk = WindowMenuMatching.collectFolderMatches(
            below: menuBarRef as! AXUIElement,
            wanted: wanted,
            projectName: projectName,
            reads: menuReads(deadline: deadline))
        if let refusal = WindowMenuMatching.walkDecision(
            matchedTitles: walk.matches.map(\.title), wanted: wanted,
            complete: walk.complete, deadlinePassed: Date() > deadline)
        {
            return .failure(refusal)
        }
        let result = AXUIElementPerformAction(
            walk.matches[0].node, kAXPressAction as CFString)
        if result == .success { return .success(()) }
        if result == .cannotComplete { return .failure(.timedOut) }
        if result == .invalidUIElement { return .failure(.appGone) }
        return .failure(.apiError(result.rawValue))
    }

    /// The pick path: only the Window menu is searched, every item in it must
    /// be readable, and exactly one must carry the exact title. Anything the
    /// walk could not see (an unreadable role or title, a subtree it could not
    /// open, the depth or time limit) refuses, because the hidden entry might
    /// be the picked window and the visible match its sibling.
    private static func selectExactWindowMenuItem(
        menuBar: AXUIElement, wanted: String, deadline: Date
    ) -> Result<Void, AXFailure> {
        var topRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                menuBar, kAXChildrenAttribute as CFString, &topRef) == .success,
            let top = topRef as? [AXUIElement]
        else {
            return .failure(.menuUnreadable)
        }
        let windowMenus = top.filter {
            stringAttribute($0, kAXTitleAttribute).map {
                WindowMenuMatching.windowMenuTitles.contains($0)
            } ?? false
        }
        guard windowMenus.count == 1, let windowMenu = windowMenus.first else {
            return .failure(.noValue)
        }
        let walk = WindowMenuMatching.collectExactEntries(
            below: windowMenu, reads: menuReads(deadline: deadline))
        let index: Int
        switch WindowMenuMatching.exactDecision(
            itemTitles: walk.entries.map(\.title), wanted: wanted,
            complete: walk.complete, deadlinePassed: Date() > deadline)
        {
        case .success(let found): index = found
        case .failure(let refusal): return .failure(refusal)
        }
        let result = AXUIElementPerformAction(
            walk.entries[index].node, kAXPressAction as CFString)
        if result == .success { return .success(()) }
        if result == .cannotComplete { return .failure(.timedOut) }
        if result == .invalidUIElement { return .failure(.appGone) }
        return .failure(.apiError(result.rawValue))
    }

    /// The Accessibility side of both menu walks. The role read comes first
    /// for every visited element and sets that element's messaging timeout to
    /// the time left before the deadline, as the walks always did.
    private static func menuReads(
        deadline: Date
    ) -> WindowMenuMatching.MenuReads<AXUIElement> {
        WindowMenuMatching.MenuReads(
            isMenuItem: { element in
                AXUIElementSetMessagingTimeout(
                    element, Float(max(0.01, deadline.timeIntervalSinceNow)))
                var roleRef: CFTypeRef?
                guard
                    AXUIElementCopyAttributeValue(
                        element, kAXRoleAttribute as CFString, &roleRef) == .success,
                    let role = roleRef as? String
                else { return .unreadable }
                return .value(role == kAXMenuItemRole)
            },
            title: { element in
                var titleRef: CFTypeRef?
                switch AXUIElementCopyAttributeValue(
                    element, kAXTitleAttribute as CFString, &titleRef)
                {
                case .success:
                    guard let title = titleRef as? String else { return .unreadable }
                    return .value(title)
                case .noValue, .attributeUnsupported: return .absent
                default: return .unreadable
                }
            },
            children: { element in
                var childrenRef: CFTypeRef?
                switch AXUIElementCopyAttributeValue(
                    element, kAXChildrenAttribute as CFString, &childrenRef)
                {
                case .success:
                    guard let children = childrenRef as? [AXUIElement] else {
                        return .unreadable
                    }
                    return .value(children)
                case .noValue, .attributeUnsupported: return .absent
                default: return .unreadable
                }
            },
            deadlinePassed: { Date() > deadline })
    }

    /// Brings the app forward without `NSRunningApplication`. Used only as the
    /// fallback when cooperative activation declines, which it may do because
    /// the panel is a `nonactivating` accessory window and therefore asks from
    /// a weaker position than a normal foreground app.
    static func makeFrontmost(pid: pid_t, budget: AXBudget) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(budget.perCall))
        return AXUIElementSetAttributeValue(
            app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// Finds the element for a token that came from the window server.
    ///
    /// Chromium exposes its tree only once the app is active, which by this
    /// point in the navigation flow it is: activation happens before the raise.
    /// The window is matched by the exact title the window server reported, so
    /// a host with several windows cannot be confused for another.
    /// Binds a window-server token to its live AX element, so the token the
    /// caller holds and the token a later focus observation mints are the same
    /// one.
    ///
    /// This has to be callable on its own. Verification compares the target
    /// token against `focusedWindowToken`, and those come from two different
    /// identity spaces: a window-server token is identified by (pid, title), an
    /// AX token by `CFEqual` on the element. VS Code publishes ZERO windows
    /// through AX while backgrounded, so every one of its tokens starts out
    /// window-server-side and can never equal an AX token until it is bound.
    /// Binding used to happen only as a side effect of the AX raise, which the
    /// permission-free channels do not perform.
    @discardableResult
    static func bindDeferredToken(
        _ token: WindowToken,
        pid: pid_t,
        budget: AXBudget,
        registry: AXWindowRegistry = .shared
    ) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if registry.element(for: token, pid: pid) != nil { return true }
        if case .resolved = resolveDeferred(
            token, pid: pid, budget: budget, registry: registry,
            waitForCompleteTree: true)
        {
            return true
        }
        return false
    }

    /// Whether the registry knows the token for this process, so a raise has
    /// something to resolve. No Accessibility call.
    static func isTokenBound(
        _ token: WindowToken, pid: pid_t, registry: AXWindowRegistry = .shared
    ) -> Bool {
        registry.isBound(token, pid: pid)
    }

    private enum DeferredResolution {
        case resolved(AXUIElement)
        /// Why nothing was bound: `.ambiguous` or `.none`.
        case unresolved(DeferredWindowSelection)
    }

    private static func resolveDeferred(
        _ token: WindowToken,
        pid: pid_t,
        budget: AXBudget,
        registry: AXWindowRegistry,
        waitForCompleteTree: Bool = false
    ) -> DeferredResolution {
        guard let wanted = registry.deferredTitle(for: token, pid: pid) else {
            return .unresolved(.none)
        }
        ElectronWindowSource.requestAccessibility(pid: pid)
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Float(budget.perCall))

        // Chromium needs a moment to publish the tree after activation, so the
        // scan budget is spent waiting for it rather than failing immediately.
        let deadline = ContinuousClock.now.advanced(by: .seconds(budget.perScan))
        repeat {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(
                application, kAXWindowsAttribute as CFString, &value) == .success,
                let windows = value as? [AXUIElement]
            {
                let titles = windows.map { stringAttribute($0, kAXTitleAttribute) }
                switch DeferredWindowSelection.select(wanted: wanted, titles: titles) {
                case .match(let index):
                    registry.bind(token, to: windows[index], pid: pid)
                    return .resolved(windows[index])
                case .ambiguous:
                    // Two windows carry the stored title. Binding either would
                    // let a sibling stand in for the target and still verify.
                    return .unresolved(.ambiguous)
                case .none:
                    break
                }
                // "Tree is up, the window is gone" is only a safe conclusion
                // when the tree is COMPLETE. Right after activation Chromium
                // publishes a partial tree, so concluding from it would give up
                // on a window that is about to appear. Keep polling; the scan
                // budget bounds the wait either way.
                if !windows.isEmpty, !waitForCompleteTree { return .unresolved(.none) }
            }
            usleep(80_000)
        } while ContinuousClock.now < deadline
        return .unresolved(.none)
    }

    /// Total reset. Correct when the app is shutting down, wrong for a missing
    /// permission: see `discardAccessibilityWindowEntries`.
    static func clearWindowRegistry() {
        AXWindowRegistry.shared.clear()
    }

    /// Drops what Accessibility gave us and keeps the window-server inventory,
    /// which was collected without any permission and therefore says nothing
    /// about whether that permission is still granted.
    static func discardAccessibilityWindowEntries() {
        AXWindowRegistry.shared.removeAXEntries()
    }

    static func retainRegistryProcesses(_ activePIDs: Set<pid_t>) {
        AXWindowRegistry.shared.retainProcesses(activePIDs)
    }

    // MARK: Attribute helpers

    private static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    private static func documentPath(_ element: AXUIElement) -> String? {
        guard let document = stringAttribute(element, kAXDocumentAttribute) else { return nil }
        if let url = URL(string: document), url.isFileURL { return url.path }
        return document.hasPrefix("/") ? document : nil
    }

    static func scanTimedOut(now: Date, deadline: Date) -> Bool {
        now > deadline
    }
}

/// Picks the window a deferred (title-only) token stands for. Pure, so the
/// refusal on duplicate titles is testable without Accessibility.
enum DeferredWindowSelection: Equatable {
    case match(Int)
    case ambiguous
    case none

    static func select(wanted: String, titles: [String?]) -> DeferredWindowSelection {
        let hits = titles.indices.filter { titles[$0] == wanted }
        switch hits.count {
        case 0: return .none
        case 1: return .match(hits[0])
        default: return .ambiguous
        }
    }

    /// What a raise reports when the selection bound nothing. Ambiguity keeps
    /// its own failure: the same raise fails the same way while both windows
    /// carry the title, so it must not read as a refused activation.
    var raiseFailure: AXFailure? {
        switch self {
        case .match: return nil
        case .ambiguous: return .ambiguousWindow
        case .none: return .noValue
        }
    }
}
