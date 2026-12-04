import XCTest
import AdapterCore
import DomainCore

final class EditorWorkspaceRecoveryPolicyTests: XCTestCase {
    private let target = WindowFingerprint(
        hostBundleID: KnownHosts.cursorBundleID,
        hostPID: 42,
        windowToken: WindowToken(rawValue: "test:42"),
        workspaceToken: nil,
        capturedAt: Date(timeIntervalSince1970: 1))

    private func unique(_ reasons: [MatchReason]) -> WindowResolution {
        .unique(candidate: target, score: 80, reasons: reasons)
    }

    func testAllowsOnlyAUniqueDirectWorkspaceOrLocatorProof() {
        for reasons in [
            [MatchReason.workspaceRootMatch],
            [.cwdWorktreeMatch],
            [.windowLocatorMatch],
        ] {
            XCTAssertTrue(
                EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                    resolution: unique(reasons), target: target, family: .vsCodeFamily,
                    sessionProcessIsLive: true, workspaceIsDirectory: true))
        }
    }

    func testProjectNameAndProcessEvidenceCannotUpgradeAnAmbiguousWorktree() {
        let twin = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID,
            hostPID: 42,
            windowToken: WindowToken(rawValue: "test:43"),
            workspaceToken: nil,
            capturedAt: Date(timeIntervalSince1970: 1))
        let resolution = WindowResolution.ambiguous(candidates: [
            RankedCandidate(
                fingerprint: target, score: 70,
                reasons: [.ancestorMatch, .projectNameMatch]),
            RankedCandidate(
                fingerprint: twin, score: 70,
                reasons: [.ancestorMatch, .projectNameMatch]),
        ])

        XCTAssertFalse(
            EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                resolution: resolution, target: target, family: .vsCodeFamily,
                sessionProcessIsLive: true, workspaceIsDirectory: true))
    }

    func testUniqueProjectNameOrMissingLiveEvidenceNeverPermitsReuse() {
        let projectOnly = unique([.ancestorMatch, .projectNameMatch])
        XCTAssertFalse(
            EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                resolution: projectOnly, target: target, family: .vsCodeFamily,
                sessionProcessIsLive: true, workspaceIsDirectory: true))
        XCTAssertFalse(
            EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                resolution: unique([.workspaceRootMatch]), target: target,
                family: .vsCodeFamily, sessionProcessIsLive: false,
                workspaceIsDirectory: true))
        XCTAssertFalse(
            EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                resolution: unique([.workspaceRootMatch]), target: target,
                family: .appleTerminal, sessionProcessIsLive: true,
                workspaceIsDirectory: true))
    }
}
