import ApplicationServices
import DomainCore
import XCTest
@testable import AccessibilityKit
@testable import AdapterCore

final class AXWindowRegistrySiblingGuardTests: XCTestCase {

    func testDoesNotOverwriteExistingLiveElementOnSameBasename() {
        let registry = AXWindowRegistry()
        let pid: pid_t = getpid()
        let elementA = AXUIElementCreateApplication(pid)
        let elementB = AXUIElementCreateApplication(pid + 1)

        let first = registry.deferredToken(
            pid: pid,
            title: "main.swift — Shared — Visual Studio Code",
            windowNumber: 101)
        let bound = registry.token(
            for: elementA,
            pid: pid,
            title: "main.swift — Shared — Visual Studio Code")
        XCTAssertEqual(bound, first)

        let sibling = registry.token(
            for: elementB,
            pid: pid,
            title: "other.swift — Shared — Visual Studio Code")
        XCTAssertNotEqual(sibling, first)
        XCTAssertEqual(
            registry.token(for: elementA, pid: pid, title: "Shared"),
            first,
            "existing live AXUIElement binding must remain intact")
    }

    func testFocusedWindowTokenDoesNotFallbackWhenTopmostCGWindowIsUnregistered() {
        let registry = AXWindowRegistry()
        let pid: pid_t = getpid()
        _ = registry.deferredToken(
            pid: pid,
            title: "main.swift — Shared — Visual Studio Code",
            windowNumber: 101)

        let token = AXClient.focusedWindowToken(
            ofPID: pid,
            budget: AXBudget(),
            registry: registry,
            isTrusted: { true },
            topmostWindowNumber: { _ in 999 })

        XCTAssertNil(
            token,
            "known but unregistered frontmost CGWindowID must not fall back to folder reconciliation")
    }

    func testDistinctMultiSegmentTitlesDoNotCrossBindAndInsidersSuffixStrips() {
        let registry = AXWindowRegistry()
        let pid: pid_t = getpid()
        let element = AXUIElementCreateApplication(pid)

        let deferredTerminalLike = registry.deferredToken(
            pid: pid,
            title: "alpha — zsh",
            windowNumber: 201)
        let otherTerminalLike = registry.token(
            for: element,
            pid: pid,
            title: "beta — zsh")
        XCTAssertNotEqual(otherTerminalLike, deferredTerminalLike)

        XCTAssertEqual(
            HostAdapters.electronProjectName(
                from: "main.swift — AISM — Visual Studio Code - Insiders"),
            "AISM")
        XCTAssertEqual(
            HostAdapters.electronProjectName(
                from: "main.swift - AISM - Visual Studio Code - Insiders"),
            "AISM")
    }
}
