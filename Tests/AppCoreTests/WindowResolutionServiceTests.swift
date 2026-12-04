import XCTest
import DomainCore
import CorrelationCore
import AdapterCore
@testable import AppCore

@MainActor
final class WindowResolutionServiceTests: XCTestCase {

    let now = Date(timeIntervalSince1970: 500_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    final class StubAdapter: HostWindowAdapter, @unchecked Sendable {
        let descriptor: HostDescriptor
        let capabilities: HostCapabilities
        var result: Result<[RawWindowFacts], AXFailure>
        init(descriptor: HostDescriptor, result: Result<[RawWindowFacts], AXFailure>) {
            self.descriptor = descriptor
            self.capabilities = CapabilityDetection.capabilities(for: descriptor)
            self.result = result
        }
        func enumerateWindows(budget: AXBudget) -> Result<[RawWindowFacts], AXFailure> { result }
        func raise(windowToken: WindowToken, budget: AXBudget) -> Result<Void, AXFailure> { .success(()) }
    }

    final class BlockingAdapter: HostWindowAdapter, @unchecked Sendable {
        let descriptor = HostDescriptor(
            profile: HostCatalog.cursor,
            bundleID: KnownHosts.cursorBundleID,
            detectedVersion: "0.45.1")
        let capabilities: HostCapabilities = .all
        let firstStarted: XCTestExpectation
        let firstGate = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var callCount = 0
        private(set) var firstRanOnMainThread = true
        let results: [[RawWindowFacts]]

        init(firstStarted: XCTestExpectation, results: [[RawWindowFacts]]) {
            self.firstStarted = firstStarted
            self.results = results
        }

        func enumerateWindows(budget: AXBudget) -> Result<[RawWindowFacts], AXFailure> {
            lock.lock()
            let index = callCount
            callCount += 1
            if index == 0 { firstRanOnMainThread = Thread.isMainThread }
            lock.unlock()
            if index == 0 {
                firstStarted.fulfill()
                _ = firstGate.wait(timeout: .now() + 2)
            }
            return .success(results[min(index, results.count - 1)])
        }

        func raise(windowToken: WindowToken, budget: AXBudget) -> Result<Void, AXFailure> {
            .success(())
        }
    }

    func cursorAdapter(_ windows: [RawWindowFacts]) -> StubAdapter {
        StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.cursor,
                bundleID: KnownHosts.cursorBundleID,
                detectedVersion: "0.45.1"),
            result: .success(windows))
    }

    func window(
        pid: Int32 = 500,
        number: Int,
        workspace: String?,
        projectName: String? = nil,
        focused: Bool = false
    ) -> RawWindowFacts {
        RawWindowFacts(
            pid: pid, processStartTimeMicros: 111,
            windowToken: WindowToken(rawValue: "test:\(number)"),
            title: "raw title", workspacePath: workspace,
            projectName: projectName, isFocused: focused)
    }

    func session(
        cwd: String, workspaceRoot: String? = nil,
        tree: [Int32] = [900, 700, 500, 1],
        pid: Int32 = 900
    ) -> SessionContext {
        SessionContext(
            identity: SessionIdentity(
                key: key,
                process: ProcessIdentity(pid: pid, startTimeMicros: 1)),
            cwd: cwd, workspaceRoot: workspaceRoot ?? cwd, processTree: tree,
            isLive: true)
    }

    func service(_ adapters: [any HostWindowAdapter], trusted: Bool = true) -> WindowResolutionService {
        WindowResolutionService(adapters: { adapters }, isTrusted: { trusted }, now: { self.now })
    }

    func testNotTrustedResolvesEverythingUnavailable() async {
        let s = service([cursorAdapter([window(number: 1, workspace: "/r/p")])], trusted: false)
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        XCTAssertEqual(s.resolution(for: key.storageKey), .unavailable(reason: .axDenied))
    }

    func testAncestryPlusWorkspaceBindsUniquely() async {
        let s = service([
            cursorAdapter([
                window(number: 1, workspace: "/r/p"),
                window(pid: 501, number: 2, workspace: "/r/other"),
            ])
        ])
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        guard case .unique(let fp, _, let reasons)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected unique, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(fp.windowToken, WindowToken(rawValue: "test:1"))
        XCTAssertTrue(reasons.contains(.ancestorMatch), "processTree linkage must score")
    }

    func testNestedCWDUsesStableWorkspaceRoot() async {
        let s = service([
            cursorAdapter([
                window(number: 1, workspace: "/r/project"),
                window(pid: 501, number: 2, workspace: "/other/project"),
            ])
        ])

        await s.resolve(sessions: [
            session(
                cwd: "/r/project/Sources/Feature",
                workspaceRoot: "/r/project"
            )
        ]).value

        guard case .unique(let fingerprint, _, let reasons)? = s.resolution(for: key.storageKey) else {
            return XCTFail("nested cwd must bind to its stable workspace")
        }
        XCTAssertEqual(fingerprint.windowToken, WindowToken(rawValue: "test:1"))
        XCTAssertTrue(reasons.contains(.workspaceRootMatch))
    }

    func testWindowsWithoutWorkspaceInfoStayAmbiguous() async {
        // Two windows of the ancestor host, neither exposing a workspace:
        // both score identically (ancestry + host), no lead -> ambiguous,
        // and an ambiguous resolution never navigates.
        let s = service([
            cursorAdapter([
                window(number: 1, workspace: nil),
                window(number: 2, workspace: nil),
            ])
        ])
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        guard case .ambiguous? = s.resolution(for: key.storageKey) else {
            return XCTFail("indistinguishable windows must stay ambiguous, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
    }

    func testSameNamedWorktreeNeverBindsTheWrongOne() async {
        // Two same-named worktrees with KNOWN roots: the scorer's hard
        // negative disqualifies the foreign root, so the session binds
        // uniquely to ITS worktree and never to the twin.
        let s = service([
            cursorAdapter([
                window(number: 1, workspace: "/wt-a/p"),
                window(number: 2, workspace: "/wt-b/p"),
            ])
        ])
        await s.resolve(sessions: [session(cwd: "/wt-a/p")]).value
        guard case .unique(let fp, _, _)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected unique bind to the matching worktree")
        }
        XCTAssertEqual(
            fp.windowToken, WindowToken(rawValue: "test:1"),
            "must never bind the same-named twin")
    }

    func testSameNamedWorktreesWithoutDirectWorkspaceEvidenceStayAmbiguous() async {
        // This exercises the production resolution service rather than a
        // hand-built WindowResolution: equal basename plus shared editor
        // ancestry must not turn either worktree into an exact target.
        let s = service([
            cursorAdapter([
                window(number: 1, workspace: nil, projectName: "p"),
                window(number: 2, workspace: nil, projectName: "p"),
            ])
        ])

        await s.resolve(sessions: [session(cwd: "/wt-a/p")]).value

        guard case .ambiguous(let candidates)? = s.resolution(for: key.storageKey) else {
            return XCTFail("same basename without direct evidence must be ambiguous")
        }
        XCTAssertEqual(candidates.count, 2)
        XCTAssertTrue(
            candidates.allSatisfy {
                $0.reasons.contains(.ancestorMatch) && $0.reasons.contains(.projectNameMatch)
            })
    }

    func testAdapterTimeoutResolvesUnavailableTimedOut() async {
        let broken = StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.appleTerminal, bundleID: KnownHosts.terminalBundleID,
                detectedVersion: "2.14"),
            result: .failure(.timedOut))
        let s = service([broken])
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        XCTAssertEqual(s.resolution(for: key.storageKey), .unavailable(reason: .timedOut))
    }

    func testHostFailureWithWorkingSecondHostStillResolves() async {
        let broken = StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.appleTerminal, bundleID: KnownHosts.terminalBundleID,
                detectedVersion: nil),
            result: .failure(.timedOut))
        let s = service([broken, cursorAdapter([window(number: 1, workspace: "/r/p")])])
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        guard case .unique? = s.resolution(for: key.storageKey) else {
            return XCTFail("one broken host must not blind the other")
        }
    }

    func testHostFailureRefusesHeuristicUniqueCandidateFromSecondHost() async {
        let broken = StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID,
                detectedVersion: "0.45.1"),
            result: .failure(.timedOut))
        let terminal = StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.appleTerminal, bundleID: KnownHosts.terminalBundleID,
                detectedVersion: "2.14"),
            result: .success([window(pid: 500, number: 1, workspace: "/r/p")]))
        let s = service([broken, terminal])
        await s.resolve(sessions: [session(cwd: "/r/p", tree: [900, 1])]).value
        XCTAssertEqual(s.resolution(for: key.storageKey), .unavailable(reason: .timedOut))
    }

    func testInvalidateClearsResolutions() async {
        let s = service([cursorAdapter([window(number: 1, workspace: "/r/p")])])
        await s.resolve(sessions: [session(cwd: "/r/p")]).value
        XCTAssertNotNil(s.resolution(for: key.storageKey))
        s.invalidate()
        XCTAssertNil(s.resolution(for: key.storageKey))
    }

    func testHostLinesDescribeAdapters() async {
        let s = service([cursorAdapter([])])
        await s.resolve(sessions: []).value
        XCTAssertEqual(s.hostLines.count, 1)
        XCTAssertTrue(s.hostLines[0].label.contains("Cursor"))
        XCTAssertTrue(s.hostLines[0].value.contains("0.45.1"))
    }

    func testCurrentCursorVersionCanPublishNavigableResolution() async {
        let unknown = StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.cursor,
                bundleID: KnownHosts.cursorBundleID,
                detectedVersion: "3.9.16"),
            result: .success([window(number: 1, workspace: "/r/p")]))
        let s = service([unknown])

        await s.resolve(sessions: [session(cwd: "/r/p")]).value

        guard case .unique? = s.resolution(for: key.storageKey) else {
            return XCTFail("verified current Cursor family should be navigable")
        }
    }

    func testSlowAdapterRunsOffMainActor() async {
        let started = expectation(description: "worker started")
        let adapter = BlockingAdapter(
            firstStarted: started,
            results: [[window(number: 1, workspace: "/r/p")]])
        let s = service([adapter])

        let task = s.resolve(sessions: [session(cwd: "/r/p")])
        await fulfillment(of: [started], timeout: 1)

        XCTAssertFalse(adapter.firstRanOnMainThread)
        // Reaching this assertion on the MainActor while the adapter is still
        // blocked is the responsiveness contract.
        adapter.firstGate.signal()
        await task.value
        XCTAssertNotNil(s.resolution(for: key.storageKey))
    }

    func testOnlyNewestGenerationIsPublished() async {
        let started = expectation(description: "first generation started")
        let adapter = BlockingAdapter(
            firstStarted: started,
            results: [
                [window(number: 1, workspace: "/r/p")],
                [window(number: 2, workspace: "/r/p")],
            ])
        let s = service([adapter])

        let oldTask = s.resolve(sessions: [session(cwd: "/r/p")])
        await fulfillment(of: [started], timeout: 1)
        let newestTask = s.resolve(sessions: [session(cwd: "/r/p")])
        adapter.firstGate.signal()
        await newestTask.value
        await oldTask.value

        guard case .unique(let fingerprint, _, _)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected newest unique result")
        }
        XCTAssertEqual(fingerprint.windowToken, WindowToken(rawValue: "test:2"))
    }

    func testStopPreventsLateAndFuturePublication() async {
        let started = expectation(description: "worker started")
        let adapter = BlockingAdapter(
            firstStarted: started,
            results: [[window(number: 1, workspace: "/r/p")]])
        let s = service([adapter])

        let oldTask = s.resolve(sessions: [session(cwd: "/r/p")])
        await fulfillment(of: [started], timeout: 1)
        s.stop()
        adapter.firstGate.signal()
        await oldTask.value
        await s.resolve(sessions: [session(cwd: "/r/p")]).value

        XCTAssertTrue(s.resolutions.isEmpty)
        XCTAssertTrue(s.hostLines.isEmpty)
    }

    // MARK: Duplicate candidates for one window

    func vsCodeAdapter(version: String, _ windows: [RawWindowFacts]) -> StubAdapter {
        StubAdapter(
            descriptor: HostDescriptor(
                profile: HostCatalog.vsCode,
                bundleID: KnownHosts.vsCodeBundleID,
                detectedVersion: version),
            result: .success(windows))
    }

    func mergingService(
        free: [RawWindowFacts], ax: [RawWindowFacts]
    ) -> WindowResolutionService {
        let descriptor = HostDescriptor(
            profile: HostCatalog.vsCode,
            bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.140.0")
        let adapter = vsCodeAdapter(version: "1.140.0", ax)
        return WindowResolutionService(
            adapters: { [adapter] },
            permissionFreeWindows: {
                [PermissionFreeWindowInventory(host: descriptor, windows: free)]
            },
            isTrusted: { true },
            now: { self.now })
    }

    /// An unverified VS Code strips the folder name from its AX copy. With
    /// last-wins dedupe that copy erased the WindowServer copy's name and
    /// every window of the editor scored the same 40 points.
    func testAXCopyWithoutProjectNameKeepsTheWindowServerName() async {
        let s = mergingService(
            free: [
                window(number: 1, workspace: nil, projectName: "AISM"),
                window(number: 2, workspace: nil, projectName: "Other"),
            ],
            ax: [
                window(number: 1, workspace: nil, focused: true),
                window(number: 2, workspace: nil),
            ])
        await s.resolve(sessions: [session(cwd: "/repo/AISM")]).value

        guard case .unique(let fp, _, let reasons)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected unique, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(fp.windowToken, WindowToken(rawValue: "test:1"))
        XCTAssertTrue(reasons.contains(.projectNameMatch))
        XCTAssertTrue(reasons.contains(.freshFocus), "the AX focus survives the merge")
        XCTAssertEqual(s.windowLabels[WindowToken(rawValue: "test:1")]?.name, "AISM")
    }

    /// The permission-free copy's workspace path (an absolute, existing
    /// directory from the title) fills the AX copy's nil path.
    func testAXCopyWithoutPathKeepsTheWindowServerPath() async {
        let s = mergingService(
            free: [
                window(number: 1, workspace: "/repo/AISM"),
                window(number: 2, workspace: "/repo/Other"),
            ],
            ax: [
                window(number: 1, workspace: nil),
                window(number: 2, workspace: nil),
            ])
        await s.resolve(sessions: [session(cwd: "/repo/AISM")]).value

        guard case .unique(let fp, _, let reasons)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected unique, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(fp.windowToken, WindowToken(rawValue: "test:1"))
        XCTAssertTrue(reasons.contains(.workspaceRootMatch))
    }

    /// The merge never invents a distinction: two windows sharing a folder
    /// name stay ambiguous and are both offered to the chooser.
    func testSameFolderNameStaysAmbiguousAfterTheMerge() async {
        let s = mergingService(
            free: [
                window(number: 1, workspace: nil, projectName: "AISM"),
                window(number: 2, workspace: nil, projectName: "AISM"),
            ],
            ax: [
                window(number: 1, workspace: nil),
                window(number: 2, workspace: nil),
            ])
        await s.resolve(sessions: [session(cwd: "/repo/AISM")]).value

        guard case .ambiguous(let candidates)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected ambiguous, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(
            Set(candidates.map(\.fingerprint.windowToken.rawValue)),
            ["test:1", "test:2"])
        XCTAssertEqual(s.windowLabels[WindowToken(rawValue: "test:1")]?.order, 0)
        XCTAssertEqual(s.windowLabels[WindowToken(rawValue: "test:2")]?.order, 1)
    }

    /// A same-named sibling opened between scans and the registry reconciled
    /// its AX element onto an existing token, so two AX facts carry one
    /// token. Neither may merge: the sibling's path and focus must not land
    /// on the first window, and the two "Shared" windows stay ambiguous.
    func testTwoAXFactsOnOneTokenNeverMergeIntoIt() async {
        let s = mergingService(
            free: [
                window(number: 1, workspace: nil, projectName: "Shared"),
                window(number: 2, workspace: nil, projectName: "Shared"),
            ],
            ax: [
                window(number: 1, workspace: nil, projectName: "Shared"),
                window(
                    number: 1, workspace: "/repo/Shared", projectName: "Shared",
                    focused: true),
            ])
        await s.resolve(sessions: [session(cwd: "/repo/Shared")]).value

        guard case .ambiguous(let candidates)? = s.resolution(for: key.storageKey) else {
            return XCTFail("expected ambiguous, got \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(
            Set(candidates.map(\.fingerprint.windowToken.rawValue)),
            ["test:1", "test:2"])
        let first = candidates.first { $0.fingerprint.windowToken.rawValue == "test:1" }
        XCTAssertEqual(
            first?.reasons.contains(.workspaceRootMatch), false,
            "the sibling's path must not move onto window 1")
        XCTAssertEqual(
            first?.reasons.contains(.freshFocus), false,
            "the sibling's focus must not move onto window 1")
    }

    func testDiscoveredVSCodeForkIsNotDisqualifiedByExpectedHosts() async {
        let forkProfile = HostCatalog.profile(
            bundleID: "com.example.VSCodiumFork",
            detectedFamily: .vsCodeFamily)!
        let forkDescriptor = HostDescriptor(
            profile: forkProfile,
            bundleID: "com.example.VSCodiumFork",
            detectedVersion: "1.99.0")
        let forkAdapter = StubAdapter(
            descriptor: forkDescriptor,
            result: .success([window(number: 1, workspace: "/r/fork")]))
        let s = service([forkAdapter])

        await s.resolve(sessions: [
            SessionContext(
                identity: SessionIdentity(
                    key: key,
                    process: ProcessIdentity(pid: 900, startTimeMicros: 1)),
                cwd: "/r/fork", workspaceRoot: "/r/fork", processTree: [900, 700, 500, 1],
                hostProgram: "vsCodeFamily", isLive: true)
        ]).value

        guard case .unique(let fp, _, _)? = s.resolution(for: key.storageKey) else {
            return XCTFail("discovered fork must not be disqualified: \(String(describing: s.resolution(for: key.storageKey)))")
        }
        XCTAssertEqual(fp.hostBundleID, "com.example.VSCodiumFork")
    }

    func testSpecificTerminalAndEditorProgramsBindWithoutDisqualification() async {
        let pairs: [(HostProfile, String, String)] = [
            (HostCatalog.iterm2, "iterm2", "3.5.10"),
            (HostCatalog.ghostty, "ghostty", "1.1.2"),
            (HostCatalog.warp, "warp", "v0.2025.03.12"),
            (HostCatalog.windsurf, "windsurf", "1.9.0"),
            (HostCatalog.zed, "zed", "0.180.0"),
        ]
        for (profile, program, version) in pairs {
            let descriptor = HostDescriptor(
                profile: profile, bundleID: profile.bundleIDs[0], detectedVersion: version)
            let adapter = StubAdapter(
                descriptor: descriptor,
                result: .success([window(number: 1, workspace: "/r/proj")]))
            let s = service([adapter])
            await s.resolve(sessions: [
                SessionContext(
                    identity: SessionIdentity(
                        key: key,
                        process: ProcessIdentity(pid: 900, startTimeMicros: 1)),
                    cwd: "/r/proj", workspaceRoot: "/r/proj", processTree: [900, 700, 500, 1],
                    hostProgram: program, isLive: true)
            ]).value
            guard case .unique(let fp, _, _)? = s.resolution(for: key.storageKey) else {
                return XCTFail("\(program) must resolve uniquely: \(String(describing: s.resolution(for: key.storageKey)))")
            }
            XCTAssertEqual(fp.hostBundleID, profile.bundleIDs[0])

            let ambiguousService = service([
                StubAdapter(
                    descriptor: descriptor,
                    result: .success([
                        window(number: 1, workspace: nil, projectName: "proj"),
                        window(number: 2, workspace: nil, projectName: "proj"),
                    ]))
            ])
            await ambiguousService.resolve(sessions: [
                SessionContext(
                    identity: SessionIdentity(
                        key: key,
                        process: ProcessIdentity(pid: 900, startTimeMicros: 1)),
                    cwd: "/r/proj", workspaceRoot: "/r/proj", processTree: [900, 700, 500, 1],
                    hostProgram: program, isLive: true)
            ]).value
            if case .unique? = ambiguousService.resolution(for: key.storageKey) {
                XCTFail("ambiguous \(program) windows must never resolve as unique")
            }
        }
    }
}
