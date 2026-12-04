import XCTest
import DomainCore
@testable import Persistence

final class BackupRetentionPolicyTests: XCTestCase {

    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func candidate(_ name: String, age: TimeInterval) -> BackupRetentionPolicy.Candidate {
        .init(name: name, modifiedAt: base.addingTimeInterval(-age))
    }

    // MARK: Kind detection

    func testRecognizesEveryOwnedSidecarKind() {
        XCTAssertEqual(BackupRetentionPolicy.kind(ofSidecar: "state.v1-backup-ABC.json", stem: "state"), .legacy)
        XCTAssertEqual(BackupRetentionPolicy.kind(ofSidecar: "state.v5-backup-ABC.json", stem: "state"), .legacy)
        XCTAssertEqual(BackupRetentionPolicy.kind(ofSidecar: "state.repaired-ABC.json", stem: "state"), .repaired)
        XCTAssertEqual(BackupRetentionPolicy.kind(ofSidecar: "state.corrupt-ABC.json", stem: "state"), .corrupt)
        XCTAssertEqual(
            BackupRetentionPolicy.kind(ofSidecar: "state.newer-schema-v7-ABC.json", stem: "state"), .newerSchema)
    }

    /// The live file, another stem, another extension and a name that merely
    /// contains "backup" are never ours to prune.
    func testIgnoresTheLiveFileAndEverythingNotOwned() {
        for name in [
            "state.json",
            "state.json.bak",
            "state.corrupt-ABC.json.tmp",
            "other.corrupt-ABC.json",
            "state.backup-ABC.json",
            "state.vault-ABC.json",
            "integration-audit.json",
            "settings.aism-backup-1-ABC.json",
        ] {
            XCTAssertNil(BackupRetentionPolicy.kind(ofSidecar: name, stem: "state"), name)
        }
    }

    // MARK: Selection

    func testKeepsTheNewestFivePerKindAndPrunesTheOldest() {
        let corrupt = (0..<7).map { candidate("state.corrupt-\($0).json", age: Double($0) * 60) }
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(corrupt, stem: "state"),
            ["state.corrupt-5.json", "state.corrupt-6.json"])
    }

    func testAtOrBelowTheCapNothingIsPruned() {
        let five = (0..<5).map { candidate("state.repaired-\($0).json", age: Double($0)) }
        XCTAssertEqual(BackupRetentionPolicy.namesToPrune(five, stem: "state"), [])
        XCTAssertEqual(BackupRetentionPolicy.namesToPrune([], stem: "state"), [])
    }

    /// Kinds do not compete: a run of repairs cannot evict the one legacy
    /// backup an older build would need, and vice versa.
    func testKindsAreBoundedIndependently() {
        var candidates = (0..<6).map { candidate("state.corrupt-\($0).json", age: Double($0)) }
        candidates += (0..<6).map { candidate("state.repaired-\($0).json", age: Double($0)) }
        candidates += (0..<6).map { candidate("state.v\($0 + 1)-backup-\($0).json", age: Double($0)) }
        candidates += (0..<6).map { candidate("state.newer-schema-v7-\($0).json", age: Double($0)) }
        // Every vN-backup is ONE kind: this seventh legacy copy competes with
        // the six above, and being oldest it goes together with the sixth.
        candidates.append(candidate("state.v9-backup-lonely.json", age: 1_000_000))

        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(candidates, stem: "state"),
            [
                "state.corrupt-5.json",
                "state.newer-schema-v7-5.json",
                "state.repaired-5.json",
                "state.v6-backup-5.json",
                "state.v9-backup-lonely.json",
            ])
    }

    /// Age alone prunes nothing: a kind with exactly five entries keeps even
    /// its ancient one.
    func testOldAgeAloneIsNoReasonToPrune() {
        var candidates = (0..<4).map { candidate("state.v6-backup-\($0).json", age: Double($0)) }
        candidates.append(candidate("state.v1-backup-ancient.json", age: 10_000_000))
        XCTAssertEqual(BackupRetentionPolicy.namesToPrune(candidates, stem: "state"), [])
    }

    /// Equal modification dates fall back to the name, so the answer does not
    /// depend on directory enumeration order.
    func testTiesAreBrokenDeterministicallyByName() {
        let tied = ["b", "a", "f", "c", "e", "d"].map { candidate("state.corrupt-\($0).json", age: 0) }
        XCTAssertEqual(BackupRetentionPolicy.namesToPrune(tied, stem: "state"), ["state.corrupt-a.json"])
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(tied.reversed(), stem: "state"),
            ["state.corrupt-a.json"])
    }

    /// The backup this load just wrote is never pruned, even when a skewed
    /// clock dates it older than its siblings.
    func testProtectedNamesSurviveEvenWhenTheyLookOldest() {
        var candidates = (0..<5).map { candidate("state.corrupt-\($0).json", age: Double($0)) }
        candidates.append(candidate("state.corrupt-just-written.json", age: 1_000))
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(
                candidates, stem: "state", protecting: ["state.corrupt-just-written.json"]),
            [])
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(candidates, stem: "state"),
            ["state.corrupt-just-written.json"],
            "without protection the same file would go, which is what protection is for")
    }

    /// Whatever is handed in that is not a sidecar of this stem is neither
    /// counted nor returned.
    func testNonSidecarCandidatesAreNeverReturned() {
        var candidates = (0..<9).map { candidate("state.corrupt-\($0).json", age: Double($0)) }
        candidates.append(candidate("state.json", age: 5_000))
        candidates.append(candidate("other.corrupt-x.json", age: 5_000))
        candidates.append(candidate("notes.json", age: 5_000))
        let pruned = BackupRetentionPolicy.namesToPrune(candidates, stem: "state")
        XCTAssertEqual(pruned.count, 4)
        XCTAssertFalse(pruned.contains("state.json"))
        XCTAssertFalse(pruned.contains("other.corrupt-x.json"))
        XCTAssertFalse(pruned.contains("notes.json"))
    }

    func testCustomKeepCount() {
        let three = (0..<3).map { candidate("state.repaired-\($0).json", age: Double($0)) }
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(three, stem: "state", keep: 1),
            ["state.repaired-1.json", "state.repaired-2.json"])
        XCTAssertEqual(
            BackupRetentionPolicy.namesToPrune(three, stem: "state", keep: 0).count, 3)
    }

    // MARK: Through the store

    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-retention-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ name: String, in dir: URL, age: TimeInterval) throws {
        let url = dir.appendingPathComponent(name)
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    /// A corrupt file arrives in a directory that already holds six corrupt
    /// quarantines, a repair backup, a symlink dressed up as a quarantine and
    /// an unrelated file. After the load: the new quarantine plus the four
    /// newest old ones remain, the two oldest are gone, and nothing else moved.
    func testWriterLoadPrunesOnlyOldSidecarsOfTheSameKind() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<6 {
            try write("state.corrupt-old\(index).json", in: dir, age: Double(index + 1) * 3_600)
        }
        try write("state.repaired-old.json", in: dir, age: 100 * 3_600)
        try write("state.v1-backup-old.json", in: dir, age: 100 * 3_600)
        try write("notes.json", in: dir, age: 100 * 3_600)
        try write("target.json", in: dir, age: 100 * 3_600)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("state.corrupt-link.json"),
            withDestinationURL: dir.appendingPathComponent("target.json"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-200 * 3_600)],
            ofItemAtPath: dir.appendingPathComponent("state.corrupt-link.json").path)
        let url = dir.appendingPathComponent("state.json")
        try Data("not json".utf8).write(to: url)

        XCTAssertEqual(
            FileStateStore(fileURL: url).loadForWriterChecked(),
            .recoveredEmpty(.corruptStateQuarantined))

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        let regularCorrupt = files.filter {
            $0.hasPrefix("state.corrupt-") && $0 != "state.corrupt-link.json"
        }
        XCTAssertEqual(regularCorrupt.count, 5, files.sorted().description)
        XCTAssertTrue(
            regularCorrupt.contains { !$0.hasPrefix("state.corrupt-old") },
            "the quarantine this load wrote is among the kept")
        for kept in 0..<4 {
            XCTAssertTrue(files.contains("state.corrupt-old\(kept).json"), "old\(kept) is among the newest four")
        }
        XCTAssertFalse(files.contains("state.corrupt-old4.json"))
        XCTAssertFalse(files.contains("state.corrupt-old5.json"))
        XCTAssertTrue(files.contains("state.corrupt-link.json"), "a symlink is never followed or removed")
        XCTAssertTrue(files.contains("target.json"), "the symlink target is untouched")
        XCTAssertTrue(files.contains("state.repaired-old.json"), "another kind is not over its cap")
        XCTAssertTrue(files.contains("state.v1-backup-old.json"))
        XCTAssertTrue(files.contains("notes.json"))
        XCTAssertFalse(files.contains("state.json"), "the corrupt live file was moved, not copied")
    }

    /// The same bound on the legacy path, where the backup is a copy and the
    /// live file must still be there afterwards.
    func testLegacyMigrationPrunesOlderLegacyBackupsButNeverTheLiveFile() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<5 {
            try write("state.v1-backup-old\(index).json", in: dir, age: Double(index + 1) * 3_600)
        }
        let url = dir.appendingPathComponent("state.json")
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/state-v1.json")
        let original = try Data(contentsOf: fixtures)
        try original.write(to: url)

        guard case .loaded = FileStateStore(fileURL: url).loadForWriterChecked() else {
            return XCTFail("V1 must load")
        }

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertTrue(files.contains("state.json"), "a legacy backup is a copy; the live file stays")
        XCTAssertEqual(try Data(contentsOf: url), original, "the live file is rewritten only by save()")
        let legacy = files.filter { $0.hasPrefix("state.v1-backup-") }
        XCTAssertEqual(legacy.count, 5, files.sorted().description)
        XCTAssertFalse(files.contains("state.v1-backup-old4.json"), "the oldest went")
        XCTAssertTrue(legacy.contains { !$0.hasPrefix("state.v1-backup-old") }, "the new backup stayed")
    }
}
