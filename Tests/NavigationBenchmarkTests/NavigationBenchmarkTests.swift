import XCTest
@testable import NavigationBenchmark

final class NavigationBenchmarkTests: XCTestCase {
    private var suiteURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Experiments/WindowNavigation/suite.json")
    }

    // MARK: The reference suite

    func testReferenceSuiteLoadsAndCoversTheDangerousCases() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)

        XCTAssertGreaterThanOrEqual(suite.scenarios.count, 10)
        let tags = Set(suite.scenarios.flatMap(\.tags))
        for required in [
            "safety", "worktree", "freshness", "pid-reuse",
            "antigravity", "captured", "locator-gap", "locator", "tty",
        ] {
            XCTAssertTrue(tags.contains(required), "missing coverage: \(required)")
        }
        XCTAssertTrue(
            suite.scenarios.contains { $0.expect == .ambiguous },
            "a suite without a refusal case cannot detect over-eager binding")
    }

    /// The whole point: the user must never be sent to a stranger's window.
    func testReferenceSuitePassesWithoutASingleFalseActivation() throws {
        let report = try NavigationRunner.run(
            suite: try NavigationSuiteIO.load(from: suiteURL),
            generatedAt: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(report.metrics.falseActivationRate, 0)
        XCTAssertEqual(
            report.metrics.decisionAccuracy, 1,
            "failing: \(report.metrics.failures)")
        XCTAssertEqual(report.metrics.ambiguityRefusalRate, 1)
        XCTAssertTrue(report.metrics.passes)
        XCTAssertGreaterThan(report.futureMetrics.scenarios, 0)
        XCTAssertTrue(report.futureMetrics.passes)
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let gated = suite.scenarios.filter { !$0.usesSignalsProductionDoesNotFill }
        XCTAssertFalse(gated.contains { $0.id == "tty-identifies-the-terminal-tab" })
        XCTAssertFalse(gated.contains { $0.id == "locator-closes-the-worktree-gap" })
        XCTAssertEqual(report.metrics.scenarios, gated.count)
    }

    /// Two worktrees of one repository look identical to every title-based
    /// heuristic. Guessing here is worse than refusing.
    func testIdenticalWorktreesRefuseWithoutAncestry() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(
            suite.scenarios.first { $0.id == "identical-worktrees" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .ambiguous)
        XCTAssertFalse(outcome.falseActivation)
    }

    func testAncestryResolvesWhatTheProjectNameCannot() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(
            suite.scenarios.first { $0.id == "identical-worktrees-with-ancestry" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .unique)
        XCTAssertFalse(outcome.falseActivation, "it must pick the window ancestry names")
        XCTAssertTrue(outcome.reasons.contains("ancestorMatch"))
    }

    func testPIDReuseDisqualifies() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(suite.scenarios.first { $0.id == "pid-reuse" })

        XCTAssertEqual(ResolutionReplay.run(scenario).decided, .unbound)
    }

    /// A unique binding that is too old must still be refused by the planner.
    func testStaleCaptureIsRefusedByThePlannerNotBoundByTheScorer() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(suite.scenarios.first { $0.id == "stale-capture" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .unique, "the binding itself is fine")
        XCTAssertTrue(outcome.refusedByPlanner, "but 45 s old must not be jumped to")
    }

    /// Recorded from the running editor with `nav-capture`: one pid for every
    /// window and no workspace path at all. Ancestry is the only thing that
    /// tells them apart.
    func testRealVSCodeShapeBindsThroughAncestry() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(
            suite.scenarios.first { $0.id == "vscode-real-shape-distinct-names" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .unique)
        XCTAssertFalse(outcome.falseActivation)
        XCTAssertTrue(outcome.reasons.contains("ancestorMatch"))
        XCTAssertTrue(outcome.reasons.contains("projectNameMatch"))
    }

    /// The gap this whole feature exists to close: without ancestry only the
    /// folder name is left, and a name alone may never bind. AISM refuses
    /// correctly and still cannot deliver the user.
    func testRealVSCodeShapeWithoutAncestryRefusesInsteadOfGuessing() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(
            suite.scenarios.first { $0.id == "vscode-real-shape-no-ancestry" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .ambiguous)
        XCTAssertFalse(outcome.falseActivation)
    }

    func testExactWindowIdentityBeatsAnIdenticalProjectName() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(suite.scenarios.first { $0.id == "exact-session-id" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .unique)
        XCTAssertFalse(outcome.falseActivation)
        XCTAssertTrue(outcome.reasons.contains("sessionIDMatch"))
    }

    /// The gap `vscode-real-shape-no-ancestry` documents, closed. Same windows,
    /// same identical folder name, no ancestry: only the hook-time token
    /// separates them.
    func testTheHookTimeLocatorClosesTheWorktreeGap() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let gap = try XCTUnwrap(
            suite.scenarios.first { $0.id == "vscode-real-shape-no-ancestry" })
        let closed = try XCTUnwrap(
            suite.scenarios.first { $0.id == "locator-closes-the-worktree-gap" })

        XCTAssertEqual(
            ResolutionReplay.run(gap).decided, .ambiguous,
            "without the locator it must still refuse")
        let outcome = ResolutionReplay.run(closed)
        XCTAssertEqual(outcome.decided, .unique)
        XCTAssertFalse(outcome.falseActivation)
        XCTAssertTrue(outcome.reasons.contains("windowLocatorMatch"))
    }

    /// The tty was carried through the whole pipeline and never scored, so it
    /// did nothing at all.
    func testTTYNowSeparatesTwoIdenticalTerminalWindows() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let scenario = try XCTUnwrap(
            suite.scenarios.first { $0.id == "tty-identifies-the-terminal-tab" })

        let outcome = ResolutionReplay.run(scenario)

        XCTAssertEqual(outcome.decided, .unique)
        XCTAssertFalse(outcome.falseActivation)
        XCTAssertTrue(outcome.reasons.contains("ttyMatch"))
    }

    // MARK: Determinism and hermeticity

    func testReplayIsDeterministic() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)
        let first = try NavigationRunner.run(suite: suite, generatedAt: Date(timeIntervalSince1970: 0))
        let second = try NavigationRunner.run(suite: suite, generatedAt: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(first, second)
    }

    /// The fixture must be structurally unable to carry a raw window title.
    /// Every text field it has is one the data inventory already sanctions:
    /// an opaque token, a bundle identifier, a path, or the folder label
    /// `WindowCandidateBuilder` derives from that path.
    func testFixtureHasNoFieldThatCouldCarryAWindowTitle() {
        let allowed: Set<String> = [
            "id", "hostBundleID", "workspaceRoot", "projectName", "sessionID",
            "windowLocatorToken", "tty",
        ]
        let mirror = Mirror(
            reflecting: FixtureWindow(
                id: "w", hostBundleID: "b", pid: 1,
                workspaceRoot: "/p", projectName: "p", sessionID: "s",
                windowLocatorToken: "vsCodeFamily:0123456789abcdef", tty: "/dev/ttys1"))
        let textFields = Set(
            mirror.children.compactMap { child -> String? in
                child.value is String ? child.label : nil
            })

        XCTAssertEqual(
            textFields, allowed,
            "a new text field needs a written justification first")
    }

    /// And no scenario in the shipped suite may have snuck one past.
    func testShippedSuiteCarriesNoTitleLikeText() throws {
        let suite = try NavigationSuiteIO.load(from: suiteURL)

        for scenario in suite.scenarios {
            for window in scenario.windows {
                // A title carries the file, the separator and the brand.
                XCTAssertFalse(window.projectName?.contains(" — ") ?? false, window.id)
                XCTAssertFalse(
                    window.projectName?.lowercased().contains("visual studio code") ?? false,
                    window.id)
            }
        }
    }

    // MARK: Validation

    func testValidationRejectsAUniqueScenarioWithoutATruthWindow() {
        let suite = NavigationSuite(
            name: "x",
            scenarios: [
                NavigationScenario(
                    id: "s", title: "s", rationale: "r",
                    session: FixtureSession(provider: "claude-code", providerSessionID: "1"),
                    windows: [FixtureWindow(id: "w", hostBundleID: "b", pid: 1)],
                    expect: .unique)
            ])

        XCTAssertThrowsError(try suite.validated()) { error in
            XCTAssertEqual(error as? NavigationSuiteError, .missingTruthWindow("s"))
        }
    }

    func testValidationRejectsAnAmbiguousScenarioWithOneWindow() {
        let suite = NavigationSuite(
            name: "x",
            scenarios: [
                NavigationScenario(
                    id: "s", title: "s", rationale: "r",
                    session: FixtureSession(provider: "claude-code", providerSessionID: "1"),
                    windows: [FixtureWindow(id: "w", hostBundleID: "b", pid: 1)],
                    expect: .ambiguous)
            ])

        XCTAssertThrowsError(try suite.validated()) { error in
            XCTAssertEqual(error as? NavigationSuiteError, .ambiguityNeedsTwoWindows("s"))
        }
    }

    func testValidationRejectsDuplicateScenarioIDs() {
        let scenario = NavigationScenario(
            id: "s", title: "s", rationale: "r",
            session: FixtureSession(provider: "claude-code", providerSessionID: "1"),
            windows: [], expect: .unbound)

        XCTAssertThrowsError(
            try NavigationSuite(name: "x", scenarios: [scenario, scenario])
                .validated())
    }

    // MARK: Report

    func testReportWritesAllThreeArtifacts() throws {
        let report = try NavigationRunner.run(
            suite: try NavigationSuiteIO.load(from: suiteURL),
            generatedAt: Date(timeIntervalSince1970: 0))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-nav-report-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        try NavigationSuiteIO.write(report: report, to: directory)

        for name in ["results.json", "report.md", "matrix.csv"] {
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(name).path), name)
        }
        let markdown = try String(
            contentsOf: directory.appendingPathComponent("report.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("Fehlaktivierung"))
        XCTAssertTrue(markdown.contains("Stufe B"), "it must point at what it cannot answer")
    }
}
