import XCTest
import Darwin
import DomainCore
@testable import SessionSourceKit

final class RosterSessionProcessLocatorTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)
    private let file = URL(fileURLWithPath: "/fixture/session/events.jsonl")
    private var candidate: RosterProcessCandidate { .init(file: file, pid: 4242) }

    private final class Probe: ProcessStartTimeProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var start: Int64 = 100
        func startTimeMicros(of pid: Int32) -> Int64? {
            lock.lock(); defer { lock.unlock() }; return start
        }
        func changeGeneration() { lock.lock(); defer { lock.unlock() }; start = 200 }
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var text = "p4242\nn/fixture/session/events.jsonl\n"
        func read() -> String { lock.lock(); defer { lock.unlock() }; return text }
        func closeFile() { lock.lock(); defer { lock.unlock() }; text = "" }
    }

    private func locate(_ output: String, candidates: [RosterProcessCandidate]? = nil) -> [String: ProcessIdentity] {
        let locator = RosterSessionProcessLocator(
            processStartTime: FakeProcessStartTime(startTimes: [4242: 100, 4343: 200]),
            commandRunner: { _ in output })
        return locator.locate(candidates: candidates ?? [candidate], now: at)
    }

    func testExactUniqueHolderBindsTheKernelGeneration() {
        XCTAssertEqual(
            locate("p4242\nn/fixture/session/events.jsonl\n")[file.path],
            ProcessIdentity(pid: 4242, startTimeMicros: 100))
    }

    func testUnrelatedProcessHoldingTheSameFileCannotReplaceRosterPID() {
        XCTAssertTrue(locate("p4343\nn/fixture/session/events.jsonl\n").isEmpty)
    }

    func testAmbiguousHoldersStayAmbiguousAfterTheFirstPIDRepeats() {
        XCTAssertTrue(
            locate("p4242\nn/fixture/session/events.jsonl\np4343\nn/fixture/session/events.jsonl\np4242\nn/fixture/session/events.jsonl\n")
                .isEmpty)
    }

    func testDuplicateDescriptorsForOneHolderAreNotAmbiguous() {
        XCTAssertNotNil(locate("p4242\nn/fixture/session/events.jsonl\nn/fixture/session/events.jsonl\n")[file.path])
    }

    func testDifferentFileAtTheSamePIDDoesNotEstablishOwnership() {
        XCTAssertTrue(locate("p4242\nn/fixture/other/events.jsonl\n").isEmpty)
    }

    func testKernelGenerationMustSurviveTheFileHolderQuery() {
        let probe = Probe()
        let locator = RosterSessionProcessLocator(
            processStartTime: probe,
            commandRunner: { _ in
                probe.changeGeneration()
                return "p4242\nn/fixture/session/events.jsonl\n"
            })
        XCTAssertTrue(locator.locate(candidates: [candidate], now: at).isEmpty)
    }

    func testPIDReuseInvalidatesACachedHolderBeforeFiveSeconds() {
        let probe = Probe()
        let locator = RosterSessionProcessLocator(
            processStartTime: probe,
            commandRunner: { _ in "p4242\nn/fixture/session/events.jsonl\n" })
        XCTAssertNotNil(locator.locate(candidates: [candidate], now: at)[file.path])
        probe.changeGeneration()
        XCTAssertTrue(locator.locate(candidates: [candidate], now: at.addingTimeInterval(1)).isEmpty)
    }

    func testHolderEvidenceExpiresAfterFiveSecondsEvenForTheSameGeneration() {
        let output = Output()
        let locator = RosterSessionProcessLocator(processStartTime: Probe(), commandRunner: { _ in output.read() })
        XCTAssertNotNil(locator.locate(candidates: [candidate], now: at)[file.path])
        output.closeFile()
        XCTAssertNotNil(
            locator.locate(candidates: [candidate], now: at.addingTimeInterval(4))[file.path],
            "file-holder evidence has an explicit five-second sampling horizon")
        XCTAssertTrue(locator.locate(candidates: [candidate], now: at.addingTimeInterval(5)).isEmpty)
    }

    func testRealLocalFileDescriptorCanBeLocatedWithoutReadingItsContents() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/sbin/lsof") else {
            throw XCTSkip("system lsof is unavailable")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-holder-fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("events.jsonl")
        try Data().write(to: file)
        let canonical = file.resolvingSymlinksInPath()
        let handle = try FileHandle(forWritingTo: canonical)
        defer { try? handle.close() }
        // The scanner and provider normally run in separate processes. Do not
        // let our synthetic provider descriptor leak into the lsof child.
        XCTAssertEqual(fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC), 0)
        let pid = ProcessInfo.processInfo.processIdentifier
        // Exercise the real command/parser/kernel path independently of the
        // production 250 ms performance budget (timeout deliberately stays unbound).
        let result = RosterSessionProcessLocator(
            cacheLifetime: 0,
            commandRunner: { arguments in
                let output = runLocatorCommand(
                    executable: URL(fileURLWithPath: "/usr/sbin/lsof"),
                    arguments: arguments, timeout: 2)
                return output
            }
        ).locate(
            candidates: [.init(file: canonical, pid: pid)], now: at)
        XCTAssertEqual(result[canonical.path]?.pid, pid)
        XCTAssertEqual(result[canonical.path]?.startTimeMicros, SysctlProcessStartTime().startTimeMicros(of: pid))
    }

    func testTwoSessionFilesKeepTheirOwnHolders() {
        let other = URL(fileURLWithPath: "/fixture/other/events.jsonl")
        let result = locate(
            "p4242\nn/fixture/session/events.jsonl\np4343\nn/fixture/other/events.jsonl\n",
            candidates: [candidate, .init(file: other, pid: 4343)])
        XCTAssertEqual(result[file.path]?.pid, 4242)
        XCTAssertEqual(result[other.path]?.pid, 4343)
    }

    func testConflictingRosterEntriesAndFailedQueriesStayUnbound() {
        XCTAssertTrue(
            locate(
                "p4242\nn/fixture/session/events.jsonl\n",
                candidates: [candidate, .init(file: file, pid: 4343)]
            ).isEmpty)
        let locator = RosterSessionProcessLocator(commandRunner: { _ in nil })
        XCTAssertTrue(locator.locate(candidates: [candidate], now: at).isEmpty)
    }

    func testQueryUsesExactPathsAndBoundsTheCandidateCount() {
        let candidates = (1...100).map {
            RosterProcessCandidate(
                file: URL(fileURLWithPath: "/fixture/\($0).jsonl"), pid: Int32($0))
        }
        let locator = RosterSessionProcessLocator(commandRunner: { arguments in
            XCTAssertEqual(Array(arguments.prefix(4)), ["-n", "-P", "-Fpn", "--"])
            XCTAssertEqual(arguments.count, 68)
            return nil
        })
        XCTAssertTrue(locator.locate(candidates: candidates, now: at).isEmpty)
    }
}
