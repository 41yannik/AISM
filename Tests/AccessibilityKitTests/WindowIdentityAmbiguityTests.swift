import AdapterCore
import ApplicationServices
import DomainCore
import XCTest
@testable import AccessibilityKit

final class WindowIdentityAmbiguityTests: XCTestCase {
    private let title = "main.swift — Shared — Visual Studio Code"

    private func fact(
        _ token: String, pid: Int32 = 501, generation: Int64? = 7,
        title: String, workspace: String? = nil, focused: Bool = false
    ) -> RawWindowFacts {
        RawWindowFacts(
            pid: pid, processStartTimeMicros: generation, windowToken: WindowToken(rawValue: token),
            title: title, workspacePath: workspace, projectName: "Shared", isFocused: focused)
    }

    func testDuplicateFullTitleCannotDonateWorkspaceOrFocusToAnArbitraryWindow() {
        let server = [fact("cg-a", title: title), fact("cg-b", title: title)]
        let ax = fact("ax-one", title: title, workspace: "/synthetic/b/Shared", focused: true)
        let merged = ElectronWindowSource.supplement(axFacts: [ax], with: server)
        XCTAssertEqual(Array(merged.prefix(2)), server)
    }

    func testAmbiguousAXFactWithExistingServerTokenCannotDonateEvidenceOrDuplicateToken() {
        let server = [fact("cg-a", title: title), fact("cg-b", title: title)]
        let ax = fact("cg-a", title: title, workspace: "/synthetic/b/Shared", focused: true)
        let merged = ElectronWindowSource.supplement(axFacts: [ax], with: server)
        XCTAssertEqual(merged, server)
    }

    func testFullTitleCannotPairAcrossProcessGeneration() {
        let server = fact("cg-a", title: title)
        let ax = fact("ax-one", generation: 8, title: title, workspace: "/synthetic/b/Shared", focused: true)
        XCTAssertEqual(ElectronWindowSource.supplement(axFacts: [ax], with: [server]), [server, ax])
    }

    func testFullTitleCannotPairWhenEitherGenerationIsMissing() {
        let generations: [(Int64?, Int64?)] = [(7, nil), (nil, 7), (nil, nil)]
        for (serverGeneration, axGeneration) in generations {
            let server = fact("cg-a", generation: serverGeneration, title: title)
            let ax = fact(
                "ax-one", generation: axGeneration, title: title,
                workspace: "/synthetic/b/Shared", focused: true)
            XCTAssertEqual(ElectronWindowSource.supplement(axFacts: [ax], with: [server]), [server, ax])
        }
    }

    func testFullTitleCannotPairAcrossProcesses() {
        let server = fact("cg-a", title: title)
        let ax = fact("ax-one", pid: 777, title: title, workspace: "/synthetic/b/Shared", focused: true)
        XCTAssertEqual(ElectronWindowSource.supplement(axFacts: [ax], with: [server]), [server, ax])
    }

    func testBoundSiblingDoesNotCreateFalseUniqueDeferredTitle() {
        let registry = AXWindowRegistry()
        let pid = getpid()
        let first = registry.deferredToken(pid: pid, title: title, windowNumber: 101)
        let firstElement = AXUIElementCreateApplication(pid)
        registry.bind(first, to: firstElement, pid: pid)
        let second = registry.deferredToken(pid: pid, title: title, windowNumber: 102)
        let otherElement = AXUIElementCreateApplication(pid + 1)

        let token = registry.token(for: otherElement, pid: pid, title: title)
        XCTAssertNotEqual(token, first)
        XCTAssertNotEqual(token, second)
        XCTAssertNil(registry.element(for: second, pid: pid))
    }

    func testPureAXTokenRefreshesItsVolatileTitleAfterRename() {
        let registry = AXWindowRegistry()
        let pid = getpid()
        let element = AXUIElementCreateApplication(pid)
        let token = registry.token(for: element, pid: pid, title: "old title")
        XCTAssertEqual(registry.token(for: element, pid: pid, title: "new title"), token)
        XCTAssertEqual(registry.windowTitle(for: token, pid: pid), "new title")
    }
}
