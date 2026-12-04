import XCTest
import DomainCore
@testable import CorrelationCore

/// Two windows of one editor process are indistinguishable by ancestry: they
/// share the pid. VS Code and Cursor expose an empty AXDocument and put only
/// the folder name in the title, so the name has to carry the distinction, and
/// it has to do it without ever binding on its own.
final class EditorWindowDisambiguationTests: XCTestCase {

    private let hostBundle = "com.microsoft.VSCode"

    private let base = Date(timeIntervalSince1970: 1_000)
    private let sessionProcess = ProcessIdentity(pid: 777, startTimeMicros: 5)

    private func candidate(
        project: String?, token: String,
        ancestors: [Int32] = [777]
    ) -> WindowCandidate {
        WindowCandidate(
            fingerprint: WindowFingerprint(
                hostBundleID: hostBundle, hostPID: 4242,
                windowToken: WindowToken(rawValue: token),
                workspaceToken: nil, capturedAt: base),
            processIdentity: nil,
            ancestorPIDs: ancestors,
            workspaceRoot: nil,
            cwd: nil,
            projectName: project,
            hostBundleID: hostBundle,
            hasFreshFocus: false,
            sessionID: nil)
    }

    private func input(_ candidates: [WindowCandidate], cwd: String) -> CorrelationInput {
        var value = CorrelationInput(
            session: SessionIdentity(
                key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
                process: sessionProcess),
            cwd: cwd, tty: nil, candidates: candidates, now: base)
        value.expectedHostBundleIDs = [hostBundle]
        return value
    }

    /// The case that produced "Mehrere mögliche Fenster" on the reference
    /// machine: two projects open in one VS Code, the session in one of them.
    func testTwoProjectsInOneEditorResolveToTheRightWindow() {
        let target = candidate(project: "AISM", token: "w1")
        let other = candidate(project: "Pacific-Datanvisualisierung", token: "w2")
        let result = CorrelationScorer.resolve(
            input([other, target], cwd: "/Users/test/Developer/AISM"))
        guard case .unique(let bound, _, let reasons) = result else {
            return XCTFail("expected a unique bind, got \(result)")
        }
        XCTAssertEqual(bound.windowToken, WindowToken(rawValue: "w1"))
        XCTAssertTrue(reasons.contains(.projectNameMatch))
    }

    /// Two worktrees of one repository carry the same name, so neither leads.
    func testTwoWindowsOfTheSameProjectNameStayAmbiguous() {
        let a = candidate(project: "AISM", token: "w1")
        let b = candidate(project: "AISM", token: "w2")
        let result = CorrelationScorer.resolve(input([a, b], cwd: "/Users/test/wt-a/AISM"))
        guard case .ambiguous = result else {
            return XCTFail("two identically named projects must not bind, got \(result)")
        }
    }

    /// A third, clearly different window does not break the tie between the
    /// two same-named ones. The scorer stays ambiguous and ranks both tied
    /// windows first, which is what the manual chooser lists; only a user
    /// pick may resolve it.
    func testSameBasenameStaysAmbiguousNextToADistinctThirdWindow() {
        let a = candidate(project: "AISM", token: "w1")
        let b = candidate(project: "AISM", token: "w2")
        let c = candidate(project: "Other", token: "w3")
        let result = CorrelationScorer.resolve(
            input([c, b, a], cwd: "/Users/test/wt-a/AISM"))
        guard case .ambiguous(let ranked) = result else {
            return XCTFail("same-named windows must not bind, got \(result)")
        }
        XCTAssertEqual(ranked.prefix(2).map(\.fingerprint.windowToken.rawValue), ["w1", "w2"])
        XCTAssertEqual(ranked[0].score, ranked[1].score)
        XCTAssertGreaterThan(ranked[1].score, ranked[2].score)
    }

    /// The rule the threshold exists for: a name with no process relationship
    /// behind it is not enough, however sole the candidate is.
    func testAProjectNameWithoutAncestryNeverBindsOnItsOwn() {
        let lonely = candidate(project: "AISM", token: "w1", ancestors: [])
        let result = CorrelationScorer.resolve(input([lonely], cwd: "/Users/test/Developer/AISM"))
        if case .unique = result {
            XCTFail("a project name alone must never bind")
        }
    }

    /// A lone window whose process the session descends from is a safe bind and
    /// stays one: that is the terminal case the sole-direct threshold exists
    /// for. Two of them are not, because ancestry cannot tell them apart.
    func testALoneWindowWithAncestryStillBinds() {
        let only = candidate(project: nil, token: "w1")
        guard
            case .unique = CorrelationScorer.resolve(
                input([only], cwd: "/Users/test/Developer/AISM"))
        else {
            return XCTFail("a single window of the session's own host must bind")
        }
    }

    func testTwoNamelessWindowsOfOneEditorStayAmbiguous() {
        let a = candidate(project: nil, token: "w1")
        let b = candidate(project: nil, token: "w2")
        guard
            case .ambiguous = CorrelationScorer.resolve(
                input([a, b], cwd: "/Users/test/Developer/AISM"))
        else {
            return XCTFail("ancestry is shared by every window of one process")
        }
    }
}
