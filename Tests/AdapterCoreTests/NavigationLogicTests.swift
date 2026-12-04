import XCTest
import DomainCore
@testable import AdapterCore

final class NavigationLogicTests: XCTestCase {

    let now = Date(timeIntervalSince1970: 400_000)
    let targetToken = WindowToken(rawValue: "test:7")

    func fingerprint(age: TimeInterval = 0) -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID, windowToken: targetToken,
            workspaceToken: "ws:abc", capturedAt: now.addingTimeInterval(-age))
    }

    // MARK: Planner table: only unique AND fresh navigates.

    func testUniqueFreshNavigates() {
        let plan = NavigationPlanner.plan(
            .unique(candidate: fingerprint(), score: 85, reasons: [.processIdentityMatch]),
            now: now)
        XCTAssertEqual(plan, .navigate(target: fingerprint()))
    }

    func testUniqueButStaleFingerprintRefuses() {
        let plan = NavigationPlanner.plan(
            .unique(candidate: fingerprint(age: 11), score: 85, reasons: []), now: now)
        XCTAssertEqual(plan, .refuse(.notFresh))
    }

    func testFutureDatedFingerprintRefuses() {
        let future = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID,
            windowToken: targetToken,
            workspaceToken: nil,
            capturedAt: now.addingTimeInterval(1))
        let plan = NavigationPlanner.plan(
            .unique(candidate: future, score: 85, reasons: []), now: now)
        XCTAssertEqual(plan, .refuse(.notFresh))
    }

    func testEveryNonUniqueResolutionRefuses() {
        let ranked = RankedCandidate(fingerprint: fingerprint(), score: 30, reasons: [.projectNameMatch])
        XCTAssertEqual(
            NavigationPlanner.plan(.ambiguous(candidates: [ranked]), now: now),
            .refuse(.ambiguous))
        XCTAssertEqual(NavigationPlanner.plan(.unbound, now: now), .refuse(.unbound))
        XCTAssertEqual(
            NavigationPlanner.plan(.stale(lastKnown: fingerprint()), now: now),
            .refuse(.stale))
        XCTAssertEqual(
            NavigationPlanner.plan(.unavailable(reason: .axDenied), now: now),
            .refuse(.unavailable(.axDenied)))
        XCTAssertEqual(NavigationPlanner.plan(nil, now: now), .refuse(.noResolution))
    }

    // MARK: Verifier table.

    func testVerifiedWhenTargetAppAndWindowAreFront() {
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: KnownHosts.cursorBundleID,
                observedFocusedWindowToken: targetToken), .verified)
    }

    func testWrongAppInFrontFails() {
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: "com.apple.Safari",
                observedFocusedWindowToken: targetToken), .failed(.wrongAppInFront))
    }

    func testWrongWindowInFrontFails() {
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: KnownHosts.cursorBundleID,
                observedFocusedWindowToken: WindowToken(rawValue: "test:9")),
            .failed(.wrongWindowInFront))
    }

    func testUnobservableFocusFailsAsUnverifiable() {
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: KnownHosts.cursorBundleID,
                observedFocusedWindowToken: nil), .failed(.unverifiable))
    }

    /// No frontmost app could be read at all. That is no statement about
    /// which app is in front, so it must claim neither the wrong one nor the
    /// right one.
    func testAnUnobservableFrontmostAppIsFrontmostUnreadableNotWrongApp() {
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: nil,
                observedFocusedWindowToken: nil), .failed(.frontmostUnreadable))
        XCTAssertEqual(
            NavigationVerifier.verify(
                target: fingerprint(),
                observedFrontmostBundleID: nil,
                observedFocusedWindowToken: targetToken), .failed(.frontmostUnreadable))
    }
}
