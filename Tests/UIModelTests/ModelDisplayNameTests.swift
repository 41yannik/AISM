import XCTest
import DomainCore
@testable import UIModel

/// B3: the client stays the client. A proven model identity is a second
/// element beside it ("Qwen Code · DeepSeek V4 Pro"), never a client of its
/// own and never shown without a structured field behind it.
final class ModelDisplayNameTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 10_000_000)

    func testKnownShapesGetAReadableName() {
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")),
            "DeepSeek V4 Pro")
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-flash")),
            "DeepSeek V4 Flash")
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max")),
            "Qwen3.8 Max")
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6")),
            "glm-4.6")
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "meta", modelID: "muse-spark-1.3")),
            "Muse Spark 1.3")
        XCTAssertEqual(
            ModelDisplayName.text(for: ModelIdentity(vendorID: "meta", modelID: "muse-wonder-1.0")),
            "Muse Wonder 1.0")
    }

    /// A bare number token cannot be prettified without guessing whether
    /// "4-5" means 4.5 or two parts, so the exact id is shown instead.
    func testAmbiguousShapesKeepTheExactID() {
        for id in [
            "claude-opus-4-5", "gpt-5.2-codex", "glm-4.6", "deepseek/deepseek-v4-pro",
            "qwen3-coder-plus:free", "deepseek--v4",
            "muse-spark-1-3", "muse-spark-1..3", "muse-spark-1.", "muse-spark-.3",
        ] {
            XCTAssertEqual(
                ModelDisplayName.text(for: ModelIdentity(vendorID: "x", modelID: id)), id)
        }
    }

    private func session(provider: String, model: ModelIdentity?) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: provider, providerSessionID: "s1"),
            cwd: "/repo/AISM", workspaceRoot: "/repo/AISM", tty: nil, parentPID: nil,
            processTree: [], activity: .working, attention: .seen, confidence: .exact,
            lifecycle: .live, activityChangedAt: base.addingTimeInterval(-60),
            lastObservedAt: base, closedAt: nil, startedAt: base.addingTimeInterval(-600),
            modelIdentity: model)
    }

    private func row(_ session: EffectiveSession) -> SessionRowModel {
        PanelViewModel.rows([session], now: base)[0]
    }

    private func ki(_ row: SessionRowModel) -> String? {
        row.detail.lines.first { $0.label == "KI" }?.value
    }

    func testRowAndHoverCardNameTheModelBesideTheClient() {
        let model = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")
        let row = row(session(provider: "qwen-code", model: model))
        XCTAssertEqual(row.providerName, "Qwen Code", "the client name itself never changes")
        XCTAssertEqual(row.modelName, "DeepSeek V4 Pro")
        XCTAssertEqual(ki(row), "Qwen Code · DeepSeek V4 Pro")
        XCTAssertTrue(
            row.accessibilityLabel.contains("Qwen Code, Modell DeepSeek V4 Pro"),
            row.accessibilityLabel)
        let board = SessionBoardProjection.boardRows(from: [row])[0]
        XCTAssertTrue(
            board.sessionSubtitle.hasPrefix("Qwen Code · DeepSeek V4 Pro · "),
            board.sessionSubtitle)
    }

    func testWithoutAnAcceptedIdentityOnlyTheClientIsShown() {
        let row = row(session(provider: "qwen-code", model: nil))
        XCTAssertNil(row.modelName)
        XCTAssertEqual(ki(row), "Qwen Code")
        XCTAssertFalse(row.accessibilityLabel.contains("Modell"))
        let board = SessionBoardProjection.boardRows(from: [row])[0]
        XCTAssertFalse(board.sessionSubtitle.contains("DeepSeek"))
        XCTAssertTrue(board.sessionSubtitle.hasPrefix("Qwen Code · "))
    }

    /// The same projection serves every client; only clients whose adapters
    /// prove a model ever carry one.
    func testTheSamePathServesEveryClient() {
        let model = ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6")
        XCTAssertEqual(ki(row(session(provider: "opencode", model: model))), "OpenCode · glm-4.6")
        XCTAssertEqual(ki(row(session(provider: "claude-code", model: nil))), "Claude Code")
    }
}
