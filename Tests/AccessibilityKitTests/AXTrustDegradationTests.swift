import XCTest
import ApplicationServices
import CoreGraphics
import AdapterCore
import DomainCore
@testable import AccessibilityKit

/// Losing Accessibility trust must degrade the feature set, not erase evidence
/// that was never obtained through Accessibility. The window-server inventory
/// carries `windowNumber` and is collected without any permission, so it has to
/// survive a denied AX check.
///
/// These tests inject `isTrusted` instead of reading the real system state: the
/// test runner inherits its host's Accessibility grant, so a test written
/// against `AXIsProcessTrusted()` passes here without exercising the untrusted
/// branch at all.
final class AXTrustDegradationTests: XCTestCase {

    /// Returns a registry holding one window-server entry and one pure AX entry
    /// for the same process, plus both tokens.
    private func makeMixedRegistry(
        pid: pid_t
    ) -> (registry: AXWindowRegistry, windowServer: WindowToken, ax: WindowToken) {
        let registry = AXWindowRegistry()
        let windowServer = registry.deferredToken(
            pid: pid, title: "alpha — WindowServer", windowNumber: CGWindowID(4_242))
        let ax = registry.token(
            for: AXUIElementCreateApplication(pid),
            pid: pid,
            title: "beta — Accessibility")

        XCTAssertNotEqual(windowServer, ax)
        XCTAssertEqual(registry.count, 2)
        return (registry, windowServer, ax)
    }

    func testMissingAXTrustKeepsWindowServerInventoryOnFocusedWindowToken() {
        let pid = getpid()
        let (registry, windowServer, ax) = makeMixedRegistry(pid: pid)

        let token = AXClient.focusedWindowToken(
            ofPID: pid,
            budget: AXBudget(perCall: 0.05, perScan: 0.2),
            registry: registry,
            isTrusted: { false })

        XCTAssertNil(token, "an untrusted client must not claim a focused window")
        XCTAssertEqual(
            registry.count, 1,
            "the permission-free window-server entry must survive missing AX trust")
        XCTAssertNotNil(registry.deferredTitle(for: windowServer, pid: pid))
        XCTAssertNil(
            registry.element(for: ax, pid: pid),
            "the pure AX entry is the one that became unreliable and must go")
    }

    func testMissingAXTrustKeepsWindowServerInventoryOnWindowFacts() {
        let pid = getpid()
        let (registry, windowServer, _) = makeMixedRegistry(pid: pid)

        let result = AXClient.windowFacts(
            ofPID: pid,
            startTimeMicros: nil,
            budget: AXBudget(perCall: 0.05, perScan: 0.2),
            registry: registry,
            isTrusted: { false })

        guard case .failure(.notTrusted) = result else {
            return XCTFail("expected .notTrusted, got \(result)")
        }
        XCTAssertEqual(registry.count, 1)
        XCTAssertNotNil(registry.deferredTitle(for: windowServer, pid: pid))
    }

    func testMissingAXTrustKeepsWindowServerInventoryOnRaise() {
        let pid = getpid()
        let (registry, windowServer, ax) = makeMixedRegistry(pid: pid)

        let result = AXClient.raise(
            windowToken: ax,
            pid: pid,
            budget: AXBudget(perCall: 0.05, perScan: 0.2),
            registry: registry,
            isTrusted: { false })

        guard case .failure(.notTrusted) = result else {
            return XCTFail("expected .notTrusted, got \(result)")
        }
        XCTAssertEqual(registry.count, 1)
        XCTAssertNotNil(registry.deferredTitle(for: windowServer, pid: pid))
    }

    func testRemoveAXEntriesKeepsWindowServerEntriesAcrossProcesses() {
        let registry = AXWindowRegistry()
        let ownPID = getpid()
        let otherPID = ownPID + 1
        let keptHere = registry.deferredToken(
            pid: ownPID, title: "kept here", windowNumber: CGWindowID(1))
        let keptThere = registry.deferredToken(
            pid: otherPID, title: "kept there", windowNumber: CGWindowID(2))
        let droppedHere = registry.token(
            for: AXUIElementCreateApplication(ownPID), pid: ownPID, title: "dropped here")
        let droppedThere = registry.token(
            for: AXUIElementCreateApplication(otherPID), pid: otherPID, title: "dropped there")
        XCTAssertEqual(registry.count, 4)

        registry.removeAXEntries()

        XCTAssertEqual(registry.count, 2)
        XCTAssertNotNil(registry.deferredTitle(for: keptHere, pid: ownPID))
        XCTAssertNotNil(registry.deferredTitle(for: keptThere, pid: otherPID))
        XCTAssertNil(registry.element(for: droppedHere, pid: ownPID))
        XCTAssertNil(registry.element(for: droppedThere, pid: otherPID))
    }

    /// `clear()` still exists for a genuine reset and must stay total, otherwise
    /// the two methods would silently mean the same thing.
    func testClearStillDropsEverythingIncludingWindowServerEntries() {
        let (registry, _, _) = makeMixedRegistry(pid: getpid())

        registry.clear()

        XCTAssertEqual(registry.count, 0)
    }

    // MARK: The path the app actually takes

    /// b59fdd2 fixed three call sites inside AXClient and missed the one the
    /// app uses: `applyAXTrustState` called `WindowNavigator.reset()` when the
    /// grant disappeared, which cleared everything including the permission-free
    /// window-server entries. Losing a permission says nothing about evidence
    /// that never needed it.
    ///
    /// This covers the seam the app calls. That `applyAXTrustState` calls it is
    /// not covered by a test: the method is private on the main actor inside
    /// AppDelegate. It rests on the call graph having exactly two callers of
    /// reset(), one in shutdown and this one, both read at the source.
    func testDiscardingAccessibilityEntriesKeepsTheWindowServerInventory() {
        let pid = getpid()
        let registry = AXWindowRegistry()
        let windowServer = registry.deferredToken(
            pid: pid, title: "kept", windowNumber: CGWindowID(7))
        let ax = registry.token(
            for: AXUIElementCreateApplication(pid), pid: pid, title: "dropped")
        XCTAssertEqual(registry.count, 2)

        registry.removeAXEntries()

        XCTAssertEqual(registry.count, 1)
        XCTAssertNotNil(registry.deferredTitle(for: windowServer, pid: pid))
        XCTAssertNil(registry.element(for: ax, pid: pid))
    }

    /// Shutdown still drops everything: the two operations must stay distinct,
    /// otherwise the fix would just be a rename.
    func testShutdownResetIsStillTotal() {
        let (registry, _, _) = makeMixedRegistry(pid: getpid())

        registry.clear()

        XCTAssertEqual(registry.count, 0)
    }
}
