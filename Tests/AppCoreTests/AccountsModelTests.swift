import XCTest
import AccountKit
import Security
@testable import AppCore
import DomainCore
import UIModel
import SessionSourceKit

/// A Keychain that fails every read with an error that is neither "missing"
/// nor "not allowed": the "other failure" case of plan P2.
private struct ThrowingSecretStore: AccountSecretStore {
    func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        .failed(errSecIO)
    }
    func setSecret(_ value: String, for accountID: String) throws {}
    func removeSecret(for accountID: String) throws {}
}

/// Holds a key and refuses to remove it, like a locked keychain.
private struct UnremovableSecretStore: AccountSecretStore {
    func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        switch itemName {
        case "openrouter": return .value("sk-or-test")
        case "cursor": return .value("sk-cursor-left")
        default: return .missing
        }
    }
    func setSecret(_ value: String, for accountID: String) throws {}
    func removeSecret(for accountID: String) throws {
        throw AccountSecretStoreError.keychain(errSecInteractionNotAllowed)
    }
}

/// Refuses to write the named items, like a locked keychain.
private struct RefusingSecretStore: AccountSecretStore {
    let base: RecordingSecretStore
    let refused: Set<String>
    var refusedValues: Set<String> = []
    func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        base.read(itemName, policy: policy)
    }
    func setSecret(_ value: String, for accountID: String) throws {
        if refused.contains(accountID) || refusedValues.contains(value) {
            throw AccountSecretStoreError.keychain(errSecInteractionNotAllowed)
        }
        try base.setSecret(value, for: accountID)
    }
    func removeSecret(for accountID: String) throws { try base.removeSecret(for: accountID) }
}

/// Plan P2: a Keychain whose answers the test scripts per item and policy,
/// recording every read with its policy and every write or removal.
private final class RecordingSecretStore: AccountSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    /// Items a read without a prompt cannot open (`.inaccessible`).
    var locked: Set<String>
    /// Items a read without a prompt fails on for another reason.
    var broken: Set<String> = []
    /// What the prompt answers per item; absent: the stored value.
    var interactiveAnswer: [String: AccountSecretRead] = [:]
    private var log: [(item: String, policy: AccountSecretReadPolicy)] = []
    private var writeLog: [String] = []
    private var interactiveThreads: [Bool] = []
    /// Set: an interactive read waits on it, standing in for an open prompt.
    var interactiveGate: DispatchSemaphore?

    init(_ values: [String: String], locked: Set<String> = []) {
        self.values = values
        self.locked = locked
    }

    var reads: [(item: String, policy: AccountSecretReadPolicy)] { lock.withLock { log } }
    var writes: [String] { lock.withLock { writeLog } }
    /// Per interactive read: whether it ran on the main thread.
    var interactiveReadsOnMainThread: [Bool] { lock.withLock { interactiveThreads } }
    func stored(_ item: String) -> String? { lock.withLock { values[item] } }
    func reads(of item: String) -> Int { reads.filter { $0.item == item }.count }

    func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        let onMainThread = Thread.isMainThread
        if policy == .interactive, let gate = lock.withLock({ interactiveGate }) {
            lock.withLock { interactiveThreads.append(onMainThread) }
            gate.wait()
            return lock.withLock {
                log.append((itemName, policy))
                return interactiveAnswer[itemName] ?? values[itemName].map(AccountSecretRead.value) ?? .missing
            }
        }
        return lock.withLock {
            log.append((itemName, policy))
            if policy == .interactive { interactiveThreads.append(onMainThread) }
            if policy == .interactive, let answer = interactiveAnswer[itemName] { return answer }
            if policy == .noninteractive, broken.contains(itemName) { return .failed(errSecIO) }
            if policy == .noninteractive, locked.contains(itemName) { return .inaccessible }
            return values[itemName].map(AccountSecretRead.value) ?? .missing
        }
    }

    func setSecret(_ value: String, for accountID: String) throws {
        lock.withLock {
            writeLog.append("set " + accountID)
            values[accountID] = value
            locked.remove(accountID)
        }
    }

    func removeSecret(for accountID: String) throws {
        lock.withLock {
            writeLog.append("remove " + accountID)
            values[accountID] = nil
        }
    }
}

private final class GateTransport: AccountHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var calls = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            calls += 1
            waiters.append(continuation)
            lock.unlock()
        }
        return (200, Data(#"{"data":{"limit":null,"usage":1}}"#.utf8))
    }

    func releaseOne() {
        lock.lock()
        let next = waiters.isEmpty ? nil : waiters.removeFirst()
        lock.unlock()
        next?.resume()
    }
}

@MainActor
private final class FactsSource {
    var facts: UsageProviderFacts?
    init(_ facts: UsageProviderFacts?) { self.facts = facts }
}

private final class FixedTransport: AccountHTTPTransport, @unchecked Sendable {
    var status = 200
    var body = #"{"data":{"limit":20,"limit_remaining":7.15,"limit_reset":"monthly","usage":99,"usage_monthly":12.85}}"#
    private(set) var calls = 0

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        calls += 1
        return (status, Data(body.utf8))
    }
}

final class ReadCounter: @unchecked Sendable {
    var count = 0
}

/// Answers by URL path: the default method's endpoint and the organization
/// endpoint of the same provider share a host (OpenRouter), so the path
/// tells them apart. Records every request with its authorization form.
private final class RoutingTransport: AccountHTTPTransport, @unchecked Sendable {
    struct Answer {
        var status: Int
        var body: String
    }
    private let lock = NSLock()
    private var answers: [String: Answer]
    private(set) var requests: [(url: URL, authorization: AccountRequestAuthorization)] = []

    init(_ answers: [String: Answer]) { self.answers = answers }

    func set(_ path: String, _ answer: Answer) {
        lock.lock()
        defer { lock.unlock() }
        answers[path] = answer
    }

    func requests(to path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.filter { $0.url.path == path }.count
    }

    func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
        try await get(url, authorization: .bearer(bearerToken))
    }

    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {
        let answer: Answer? = lock.withLock {
            requests.append((url, authorization))
            return answers[url.path]
        }
        guard let answer else { throw URLError(.cannotFindHost) }
        return (answer.status, Data(answer.body.utf8))
    }
}

@MainActor
final class SignInEventLog {
    private(set) var entries: [String] = []
    func record(_ entry: String) { entries.append(entry) }
}

@MainActor
final class AccountsModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var logins: [(path: String, arguments: [String])] = []
    private var loginCommands: [String] = []
    private var logouts: [(path: String, arguments: [String], command: String)] = []
    private var handOvers: [(path: String, arguments: [String], payload: Data)] = []
    /// Every executable path the fake `openTerminal` was asked to run.
    private var terminals: [String] = []
    /// Catalog command passed with each Terminal open, in the same order.
    private var terminalCommands: [String] = []
    /// Whether each Terminal open runs the program (TUI route) or opens a
    /// window for the typed command line, in the same order.
    private var terminalRunsProgram: [Bool] = []
    /// Runs inside the fake `runKeyHandOver`, while the hand-over is in flight.
    private var whileHandingOver: (() -> Void)?
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-accounts-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel(
        secrets: AccountSecretStore = InMemorySecretStore(),
        transport: AccountHTTPTransport = FixedTransport(),
        executables: Set<String> = ["claude", "codex", "grok"],
        status: [String: (Int32, String)] = [:],
        stderr: [String: String] = [:],
        files: Set<String> = [],
        claude: ClaudeQuotaSnapshot? = nil,
        claudeFile: SnapshotBox? = nil,
        claudeLive: @escaping (String) async -> ClaudeUsageQuota.Reading? = { _ in nil },
        codex: (windows: [UsageWindow], observedAt: Date)? = nil,
        codexPlan: (plan: CodexPlan?, observedAt: Date)? = nil,
        codexLogWindows: (windows: [UsageWindow], observedAt: Date)? = nil,
        codexLogReads: ReadCounter? = nil,
        duringCodexLogRead: (@Sendable () -> Void)? = nil,
        fileModified: [String: Date] = [:],
        world existingWorld: LiveWorld? = nil,
        codexLive: @escaping (String) async -> CodexAppServerQuota.Reading? = { _ in nil },
        fingerprint: ((String) -> String?)? = nil,
        slowStatus: ((String) async -> (Int32, String)?)? = nil,
        events: SignInEventLog? = nil,
        loginOutcome: CLILoginRunner.Outcome = .exited(0),
        providerFacts: @escaping @MainActor (String) -> UsageProviderFacts? = { _ in nil },
        sessionModelTokens:
            @escaping @MainActor (String)
            -> (totals: UsageTokenTotals, incomplete: Bool)? = { _ in nil },
        duringLogin: (@Sendable () -> Void)? = nil,
        logoutOutcome: CLILoginRunner.Outcome = .exited(0),
        filesAfterLogout: Set<String>? = nil,
        statusAfterLogout: [String: (Int32, String)]? = nil,
        handOverOutcome: CLILoginRunner.Outcome = .exited(0),
        statusAfterHandOver: [String: (Int32, String)]? = nil,
        terminalOpens: Bool = true,
        clock: SettableClock? = nil
    ) -> AccountsModel {
        let now = self.now
        // What the provider's own logout changes: its credential file or
        // what its status command says. Nothing else is touched.
        let world = existingWorld ?? LiveWorld(files: files, status: status)
        return AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: transport),
                executablePath: { executables.contains($0) ? "/bin/\($0)" : nil },
                runStatus: { path, arguments in
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    if let slowStatus, let answer = await slowStatus(name) {
                        return (exitCode: answer.0, stdout: answer.1, stderr: "")
                    }
                    world.statusArguments[name] = arguments
                    return world.status[name].map {
                        (exitCode: $0.0, stdout: $0.1, stderr: stderr[name] ?? "")
                    }
                },
                homeFileExists: { world.files.contains($0) },
                homeFileFingerprint: fingerprint,
                claudeSnapshot: { claudeFile.map { $0.value } ?? claude },
                codexWindows: { codex },
                codexLogs: {
                    codexLogReads?.count += 1
                    duringCodexLogRead?()
                    return CodexQuotaFile.Report(windows: codexLogWindows, plan: codexPlan)
                },
                homeFileModified: { world.modified[$0] ?? fileModified[$0] },
                codexLiveQuota: codexLive,
                claudeLiveQuota: claudeLive,
                providerFacts: providerFacts,
                sessionModelTokens: sessionModelTokens,
                runLogin: { [weak self] path, arguments, command, _ in
                    events?.record("runLogin")
                    duringLogin?()
                    self?.logins.append((path, arguments))
                    self?.loginCommands.append(command)
                    return loginOutcome
                },
                runLogout: { [weak self] path, arguments, command in
                    events?.record("runLogout")
                    self?.logouts.append((path, arguments, command))
                    if let filesAfterLogout { world.files = filesAfterLogout }
                    if let statusAfterLogout { world.status = statusAfterLogout }
                    return logoutOutcome
                },
                runKeyHandOver: { [weak self] path, arguments, payload in
                    events?.record("runKeyHandOver")
                    self?.handOvers.append((path, arguments, payload))
                    self?.whileHandingOver?()
                    if let statusAfterHandOver { world.status = statusAfterHandOver }
                    return handOverOutcome
                },
                openTerminal: { [weak self] path, command, runsProgram in
                    events?.record("openTerminal")
                    self?.terminals.append(path)
                    self?.terminalCommands.append(command)
                    self?.terminalRunsProgram.append(runsProgram)
                    return terminalOpens
                },
                yieldActivation: { events?.record("yield") },
                hideSettings: { events?.record("hide") },
                restoreSettings: { events?.record("restore") },
                now: { clock?.value ?? now }))
    }

    final class LiveWorld: @unchecked Sendable {
        var files: Set<String>
        var status: [String: (Int32, String)]
        var statusArguments: [String: [String]] = [:]
        /// File modification times that override `fileModified`.
        var modified: [String: Date] = [:]
        init(files: Set<String>, status: [String: (Int32, String)]) {
            self.files = files
            self.status = status
        }
    }

    func testNothingConnectedReadsNotConnectedAndMissingClientsAreNamed() async {
        let model = makeModel(
            executables: ["claude", "codex"],
            status: [
                "claude": (1, #"{"loggedIn":false}"#),
                "codex": (1, "Not logged in"),
            ])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedOut)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedOut)
        XCTAssertEqual(model.account(id: "grok")?.signIn, .clientMissing)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .signedOut)
        XCTAssertTrue(model.accounts.allSatisfy { $0.quota == .notConnected })
    }

    func testClaudeSnapshotIsShownFreshOrOld() async throws {
        let fresh = ClaudeQuotaSnapshot(
            observedAt: now.addingTimeInterval(-60).timeIntervalSince1970,
            windows: [
                .init(minutes: 10_080, usedPercent: 40, resetsAt: Int(now.timeIntervalSince1970) + 3600),
                .init(minutes: 300, usedPercent: 12.5, resetsAt: Int(now.timeIntervalSince1970) + 600),
            ])
        let clock = SettableClock(now)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)],
            claude: fresh, clock: clock)
        await signInSeenEarlier(model, clock)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Max"))
        guard case .current(.windows(let windows), _)? = model.account(id: "claude")?.quota else {
            return XCTFail("expected current windows")
        }
        XCTAssertEqual(windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(windows.map(\.usedPercent), [12.5, 40])

        // Operator decision 2026-10-01: a signed-in account always shows its
        // last value; the overview prints its age instead of hiding it.
        let old = ClaudeQuotaSnapshot(
            observedAt: now.addingTimeInterval(-3 * 3_600).timeIntervalSince1970,
            windows: fresh.windows)
        let oldClock = SettableClock(now)
        let oldModel = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)], claude: old, clock: oldClock)
        await signInSeenEarlier(oldModel, oldClock)
        await oldModel.performRefresh(force: true)
        let expected = ClaudeQuotaFile.usageWindows(from: old)
            .sorted { $0.windowMinutes < $1.windowMinutes }
        XCTAssertEqual(
            oldModel.account(id: "claude")?.quota,
            .current(.windows(expected), observedAt: old.observedDate))
    }

    /// Plan F10: a pass a day before `now`, so the sign-in AISM saw comes
    /// before the snapshots a test reads; the clock then stands at `now`.
    private func signInSeenEarlier(_ model: AccountsModel, _ clock: SettableClock) async {
        clock.value = now.addingTimeInterval(-86_400)
        await model.performRefresh(force: true)
        clock.value = now
    }

    /// Plan F10 (S-07): a snapshot from before the first signed-in check of
    /// this process may be another sign-in's, so it shows no number; one
    /// written after it does.
    func testAClaudeSnapshotFromBeforeTheSeenSignInShowsNoValue() async {
        let file = SnapshotBox(claudeSnapshot(40, observedAgo: 120))
        let clock = SettableClock(now)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claudeFile: file, claudeLive: { _ in nil }, clock: clock)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.quota, .noRecentValue)

        clock.value = now.addingTimeInterval(600)
        let after = claudeSnapshot(55, observedAgo: -300)
        file.value = after
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(
                .windows(ClaudeQuotaFile.usageWindows(from: after)),
                observedAt: after.observedDate))
    }

    /// Plan F10: a changed plan and a return from signed out each move the
    /// gate, and the value shown before it goes with it.
    func testAClaudePlanChangeOrNewSignInMovesTheGate() async {
        let world = LiveWorld(
            files: [], status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"pro"}"#)])
        let file = SnapshotBox(nil)
        let clock = SettableClock(now.addingTimeInterval(-7_200))
        let model = makeModel(
            claudeFile: file, claudeLive: { _ in nil }, world: world, clock: clock)
        await model.performRefresh(force: true)
        clock.value = now
        let shown = claudeSnapshot(40, observedAgo: 3_600)
        file.value = shown
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(
                .windows(ClaudeQuotaFile.usageWindows(from: shown)),
                observedAt: shown.observedDate),
            "written after the Pro sign-in was seen")

        world.status["claude"] = (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Max"))
        XCTAssertEqual(model.account(id: "claude")?.quota, .noRecentValue, "the plan changed")

        // Back to the earlier plan: still a change against the last seen one.
        clock.value = now.addingTimeInterval(-600)
        file.value = claudeSnapshot(45, observedAgo: 1_200)
        world.status["claude"] = (1, #"{"loggedIn":false}"#)
        await model.performRefresh(force: true)
        world.status["claude"] = (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)
        clock.value = now
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "claude")?.quota, .noRecentValue,
            "a snapshot from before the new sign-in shows no number")
    }

    /// Plan F10: a changed sign-in method moves the gate like a changed
    /// plan; `claude auth status` reports it next to the plan.
    func testAClaudeMethodChangeMovesTheGate() async {
        let world = LiveWorld(
            files: [],
            status: ["claude": (0, #"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"pro"}"#)])
        let file = SnapshotBox(nil)
        let clock = SettableClock(now.addingTimeInterval(-7_200))
        let model = makeModel(
            claudeFile: file, claudeLive: { _ in nil }, world: world, clock: clock)
        await model.performRefresh(force: true)
        clock.value = now
        let shown = claudeSnapshot(40, observedAgo: 3_600)
        file.value = shown
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(
                .windows(ClaudeQuotaFile.usageWindows(from: shown)),
                observedAt: shown.observedDate))

        world.status["claude"] = (0, #"{"loggedIn":true,"authMethod":"console","subscriptionType":"pro"}"#)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Pro"))
        XCTAssertEqual(model.account(id: "claude")?.quota, .noRecentValue, "the method changed")
    }

    /// Plan F4 with F10: Claude Code's "no subscription limit" belongs to the
    /// sign-in it answered for. When the gate moves, the statement goes too.
    func testANewClaudeSignInForgetsTheNoLimitStatement() async {
        let world = LiveWorld(
            files: [], status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"pro"}"#)])
        let answered = LockedList<Bool>()
        let model = makeModel(
            claudeLive: { _ in
                if answered.values.isEmpty {
                    answered.append(true)
                    return .init(windows: [], limitsProvided: false)
                }
                return nil
            },
            world: world)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.quota, .notProvided)

        world.status["claude"] = (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Max"))
        XCTAssertEqual(
            model.account(id: "claude")?.quota, .noRecentValue,
            "the earlier sign-in's statement is not this one's")
    }

    private func claudeSnapshot(_ weekly: Double, observedAgo seconds: TimeInterval) -> ClaudeQuotaSnapshot {
        ClaudeQuotaSnapshot(
            observedAt: now.addingTimeInterval(-seconds).timeIntervalSince1970,
            windows: [
                .init(
                    minutes: 10_080, usedPercent: weekly,
                    resetsAt: Int(now.timeIntervalSince1970) + 86_400)
            ])
    }

    /// The 2026-10-07 regression: only VS Code sessions ran, the status-line
    /// snapshot froze, and the overview showed it for hours. Claude Code's
    /// own answer wins over any snapshot, on the first open after a start.
    func testClaudeLiveAnswerBeatsAnOlderSnapshot() async {
        let calls = LockedList<String>()
        let live = window(63, 10_080, resetIn: 86_400)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)],
            claude: claudeSnapshot(53, observedAgo: 20 * 3_600),
            claudeLive: { path in
                calls.append(path); return .init(windows: [live])
            })
        await model.performRefresh(force: false)
        XCTAssertEqual(calls.values, ["/bin/claude"])
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(.windows([live]), observedAt: now))
    }

    /// No answer from Claude Code: the snapshot stays the source.
    func testClaudeLiveFailureFallsBackToTheSnapshot() async {
        let snapshot = claudeSnapshot(40, observedAgo: 120)
        let clock = SettableClock(now)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claude: snapshot, claudeLive: { _ in nil }, clock: clock)
        await signInSeenEarlier(model, clock)
        await model.performRefresh(force: true)
        let expected = ClaudeQuotaFile.usageWindows(from: snapshot)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(.windows(expected), observedAt: snapshot.observedDate))
    }

    /// A newer snapshot always replaces an older shown value, however often
    /// the live read fails. This is the "never frozen" guarantee.
    func testANewerSnapshotReplacesTheShownValue() async {
        let file = SnapshotBox(claudeSnapshot(40, observedAgo: 600))
        let clock = SettableClock(now)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claudeFile: file, claudeLive: { _ in nil }, clock: clock)
        await signInSeenEarlier(model, clock)
        await model.performRefresh(force: true)
        let newer = claudeSnapshot(55, observedAgo: 30)
        file.value = newer
        await model.performRefresh(force: false)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(
                .windows(ClaudeQuotaFile.usageWindows(from: newer)),
                observedAt: newer.observedDate))
    }

    /// A failed live read never puts an older snapshot over a newer live
    /// answer.
    func testAnOlderSnapshotNeverReplacesANewerLiveAnswer() async {
        let answers = LockedList<ClaudeUsageQuota.Reading?>()
        let live = window(63, 10_080, resetIn: 86_400)
        answers.append(.init(windows: [live]))
        answers.append(nil)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claude: claudeSnapshot(53, observedAgo: 3_600),
            claudeLive: { _ in answers.removeFirst() ?? nil })
        await model.performRefresh(force: true)
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(.windows([live]), observedAt: now))
    }

    /// Claude Code is not relaunched on every open: any attempt, answered or
    /// not, arms the one-minute throttle; a forced refresh always asks.
    func testClaudeLiveReadIsThrottledUnlessForced() async {
        let calls = LockedList<String>()
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claudeLive: { path in
                calls.append(path); return nil
            })
        await model.performRefresh(force: false)
        await model.performRefresh(force: false)
        XCTAssertEqual(calls.values.count, 1)
        await model.performRefresh(force: true)
        XCTAssertEqual(calls.values.count, 2)
    }

    /// Plan F4: Claude Code's explicit "no subscription limit" reads as not
    /// provided, survives a throttled pass over an older snapshot, and yields
    /// only to a snapshot written after it.
    func testClaudeNoSubscriptionLimitIsNotProvided() async {
        let file = SnapshotBox(claudeSnapshot(40, observedAgo: 600))
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)],
            claudeFile: file,
            claudeLive: { _ in .init(windows: [], limitsProvided: false) })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.quota, .notProvided)
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "claude")?.quota, .notProvided)
        let newer = claudeSnapshot(55, observedAgo: -30)
        file.value = newer
        await model.performRefresh(force: false)
        XCTAssertEqual(
            model.account(id: "claude")?.quota,
            .current(
                .windows(ClaudeQuotaFile.usageWindows(from: newer)),
                observedAt: newer.observedDate))
        // No answer is no statement: without a snapshot it stays no value.
        let unanswered = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)], claudeLive: { _ in nil })
        await unanswered.performRefresh(force: true)
        XCTAssertEqual(unanswered.account(id: "claude")?.quota, .noRecentValue)
    }

    /// Signed out or without the CLI, Claude Code is never asked.
    func testClaudeLiveReadNeedsASignedInClient() async {
        let calls = LockedList<String>()
        let signedOut = makeModel(
            status: ["claude": (1, #"{"loggedIn":false}"#)],
            claudeLive: { path in
                calls.append(path); return nil
            })
        await signedOut.performRefresh(force: true)
        let missing = makeModel(
            executables: ["codex"],
            claudeLive: { path in
                calls.append(path); return nil
            })
        await missing.performRefresh(force: true)
        XCTAssertEqual(calls.values, [])
        XCTAssertEqual(signedOut.account(id: "claude")?.quota, .notConnected)
    }

    /// An open overview refreshes itself; after the last surface closed it
    /// stops asking.
    func testAnOpenSurfaceRefreshesItselfUntilItCloses() async throws {
        let calls = CallCounter()
        let clock = SteppingClock(start: now, step: 120)
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "claude" ? "/bin/claude" : nil },
                runStatus: { path, _ in
                    path == "/bin/claude" ? (0, #"{"loggedIn":true}"#, "") : nil
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                claudeLiveQuota: { _ in
                    calls.increment(); return nil
                },
                runLogin: { _, _, _, _ in .exited(0) },
                now: { clock.next() },
                checkRetryDelay: 0,
                autoRefreshInterval: 0.05))
        model.surfaceDidOpen()
        let deadline = Date().addingTimeInterval(5)
        while calls.value < 3, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertGreaterThanOrEqual(calls.value, 3, "the open overview asks again by itself")
        model.surfaceDidClose()
        try await Task.sleep(nanoseconds: 300_000_000)
        let settled = calls.value
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(calls.value, settled, "no refresh after the last surface closed")
    }

    /// Windows past their reset are kept (the overview shows "Unbekannt"
    /// over an empty dimmed bar instead of an old percentage); only a future
    /// timestamp is refused.
    func testWindowsPastTheirResetStayButFutureSamplesDoNot() {
        let reset = UsageWindow(
            validatedPercent: 90, windowMinutes: 300,
            resetsAt: now.addingTimeInterval(-1))!
        XCTAssertEqual(
            AccountsModel.windowState([reset], observedAt: now, now: now),
            .current(.windows([reset]), observedAt: now))
        XCTAssertEqual(
            AccountsModel.windowState([reset], observedAt: now.addingTimeInterval(600), now: now),
            .noRecentValue)
    }

    func testCodexUsesTheFreshestRolloutWindows() async {
        let window = UsageWindow(
            validatedPercent: 19, windowMinutes: 300,
            resetsAt: now.addingTimeInterval(900))!
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([window], now.addingTimeInterval(-30)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "ChatGPT"))
        XCTAssertEqual(
            model.account(id: "codex")?.quota,
            .current(.windows([window]), observedAt: now.addingTimeInterval(-30)))
    }

    // MARK: Codex limits through `codex app-server` (ADR-021, 2026-10-07)

    private func window(_ percent: Double, _ minutes: Int, resetIn seconds: TimeInterval) -> UsageWindow {
        UsageWindow(
            validatedPercent: percent, windowMinutes: minutes,
            resetsAt: now.addingTimeInterval(seconds))!
    }

    /// Codex's own answer wins without a session and fully replaces older
    /// log windows (one once carried a wrong weekly reset).
    func testCodexLiveAnswerReplacesOlderLogWindows() async {
        let staleWeekly = window(80, 10080, resetIn: 30 * 86_400)
        let live = [window(12, 300, resetIn: 3_600), window(40, 10080, resetIn: 86_400)]
        let paths = LockedList<String>()
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([staleWeekly], now.addingTimeInterval(-7_200)),
            codexLive: { path in
                paths.append(path)
                return .init(windows: live, plan: .plus)
            })
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(live), observedAt: now))
        XCTAssertEqual(paths.values, ["/bin/codex"], "the vetted path of the codex CLI")
    }

    func testCodexWithoutALiveAnswerFallsBackToTheLocalWindows() async {
        let local = window(19, 300, resetIn: 900)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([local], now.addingTimeInterval(-30)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)])
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "codex")?.quota,
            .current(.windows([local]), observedAt: now.addingTimeInterval(-30)))
    }

    /// Plan F6: a fallback window Codex wrote before the current sign-in
    /// could belong to another account. Gated on the modification time of
    /// `~/.codex/auth.json`, like the plan label; no readable time, no window.
    func testCodexFallbackWindowsNeedTheCurrentSignIn() async {
        let local = window(19, 300, resetIn: 900)
        let signedInAt = now.addingTimeInterval(-600)
        for (observedAt, modified, expectCurrent) in [
            (now.addingTimeInterval(-1_200), Optional(signedInAt), false),
            (signedInAt, Optional(signedInAt), false),
            (now.addingTimeInterval(-30), Optional(signedInAt), true),
            (now.addingTimeInterval(-30), nil, false),
        ] {
            let files = modified.map { [".codex/auth.json": $0] } ?? [:]
            let session = makeModel(
                status: ["codex": (0, "Logged in using ChatGPT")],
                codex: ([local], observedAt), fileModified: files)
            let logs = makeModel(
                status: ["codex": (0, "Logged in using ChatGPT")],
                codexLogWindows: ([local], observedAt), fileModified: files)
            // A session that predates sign-in cannot mask a valid newer log.
            if modified != nil && !expectCurrent {
                let current = window(12, 300, resetIn: 900)
                let loggedAt = now.addingTimeInterval(-10)
                let reads = ReadCounter()
                let combined = makeModel(
                    status: ["codex": (0, "Logged in using ChatGPT")],
                    codex: ([local], observedAt), codexLogWindows: ([current], loggedAt),
                    codexLogReads: reads, fileModified: files)
                await combined.performRefresh(force: true)
                XCTAssertEqual(
                    combined.account(id: "codex")?.quota,
                    .current(.windows([current]), observedAt: loggedAt))
                XCTAssertEqual(reads.count, 1)
            }
            for model in [session, logs] {
                await model.performRefresh(force: true)
                XCTAssertEqual(
                    model.account(id: "codex")?.quota,
                    expectCurrent
                        ? .current(.windows([local]), observedAt: observedAt) : .noRecentValue,
                    "observed \(observedAt), signed in \(String(describing: modified))")
            }
        }
    }

    /// Plan F6: a newer sign-in also takes the shown live value with it when
    /// the next live read fails; it could be the other account's.
    func testANewerCodexSignInDropsTheShownValue() async {
        let answers = LockedList<CodexAppServerQuota.Reading?>()
        let live = [window(12, 300, resetIn: 3_600)]
        answers.append(.init(windows: live, plan: nil))
        answers.append(nil)
        answers.append(nil)
        let world = LiveWorld(files: [], status: ["codex": (0, "Logged in using ChatGPT")])
        world.modified[".codex/auth.json"] = now.addingTimeInterval(-3_600)
        let model = makeModel(world: world, codexLive: { _ in answers.removeFirst() ?? nil })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(live), observedAt: now))
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "codex")?.quota, .current(.windows(live), observedAt: now),
            "same sign-in: the failed read keeps the value")

        world.modified[".codex/auth.json"] = now
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
    }

    func testCodexCredentialRemovalDuringFailedLiveReadDropsTheShownValue() async {
        let path = AccountsModel.codexCredentialPath
        let live = [window(12, 300, resetIn: 3_600)]
        let world = LiveWorld(files: [path], status: ["codex": (0, "Logged in using ChatGPT")])
        world.modified[path] = now.addingTimeInterval(-3_600)
        let calls = LockedList<Int>()
        let gate = LiveGate()
        let model = makeModel(
            world: world,
            codexLive: { _ in
                calls.append(1)
                if calls.values.count == 1 {
                    return .init(windows: live, plan: .plus)
                }
                _ = await gate.firstCallWaits()
                return nil
            })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(live), observedAt: now))

        let refresh = Task { await model.performRefresh(force: true) }
        await waitUntil { gate.entered }
        world.files.remove(path)
        world.modified[path] = nil
        gate.release()
        await refresh.value

        XCTAssertEqual(calls.values.count, 3, "the failed read retries once after the credential disappears")
        XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
        XCTAssertEqual(model.account(id: "codex")?.cliSignIn, .signedIn(plan: "ChatGPT"))
    }

    func testCodexWithoutAnyValueReadsNoRecentValue() async {
        let model = makeModel(status: ["codex": (0, "Logged in using ChatGPT")])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
    }

    /// A failed live read never swaps a newer reading for an older log value.
    func testAFailedLiveReadKeepsTheNewerReadingShown() async {
        let answers = LockedList<CodexAppServerQuota.Reading?>()
        let live = [window(12, 300, resetIn: 3_600)]
        answers.append(.init(windows: live, plan: nil))
        answers.append(nil)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([window(70, 300, resetIn: 600)], now.addingTimeInterval(-600)),
            codexLive: { _ in answers.removeFirst() ?? nil })
        await model.performRefresh(force: true)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(live), observedAt: now))
    }

    /// Asked at most once a minute unless forced, like the balance endpoints;
    /// "Aktualisieren" always asks again.
    func testCodexLiveReadIsThrottledUnlessForced() async {
        let calls = LockedList<String>()
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codexLive: { path in
                calls.append(path)
                return .init(windows: [UsageWindow(validatedPercent: 5, windowMinutes: 300)!], plan: nil)
            })
        await model.performRefresh(force: false)
        await model.performRefresh(force: false)
        XCTAssertEqual(calls.values.count, 1)
        await model.performRefresh(force: true)
        XCTAssertEqual(calls.values.count, 2)
    }

    /// A failing or hanging Codex is not relaunched on every open: any
    /// attempt, answered or not, arms the one-minute throttle.
    func testAFailedLiveReadAlsoThrottlesTheNextAttempt() async {
        let calls = LockedList<String>()
        let local = window(19, 300, resetIn: 900)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([local], now.addingTimeInterval(-30)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { path in
                calls.append(path); return nil
            })
        await model.performRefresh(force: false)
        await model.performRefresh(force: false)
        XCTAssertEqual(calls.values.count, 1, "no relaunch within a minute after a failure")
        XCTAssertEqual(
            model.account(id: "codex")?.quota,
            .current(.windows([local]), observedAt: now.addingTimeInterval(-30)),
            "the local value stays shown meanwhile")
        await model.performRefresh(force: true)
        XCTAssertEqual(calls.values.count, 2, "a forced refresh always asks")
    }

    /// `~/.codex/auth.json` changes during the read and again during the
    /// one retry (another `codex login`): no answer is stable, both are
    /// discarded like a failed read.
    func testAnAnswerDuringRepeatedCredentialChangesIsDiscarded() async {
        let credential = LockedList<String>()
        credential.append("account-0")
        let calls = LockedList<Int>()
        let local = window(19, 300, resetIn: 900)
        let other = window(90, 300, resetIn: 600)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([local], now.addingTimeInterval(-30)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in
                calls.append(1)
                _ = credential.removeFirst()
                credential.append("account-\(calls.values.count)")
                return .init(windows: [other], plan: .pro)
            },
            fingerprint: { $0 == ".codex/auth.json" ? credential.values.first : nil })
        await model.performRefresh(force: true)
        XCTAssertEqual(calls.values.count, 2, "one immediate retry, no more")
        XCTAssertEqual(
            model.account(id: "codex")?.quota, .noRecentValue,
            "The open rollout predates both observed credential changes.")
        XCTAssertEqual(
            model.account(id: "codex")?.signIn, .signedIn(plan: "ChatGPT"),
            "the old account's plan is not taken either")
    }

    /// Codex rewrites `auth.json` when it refreshes its token, typically on
    /// the first start after idle: the read during the rewrite is retried at
    /// once, and the retry, with the file stable, is taken.
    func testACredentialRewriteDuringTheReadIsRetriedOnce() async {
        let credential = LockedList<String>()
        credential.append("token-old")
        let answers = LockedList<CodexAppServerQuota.Reading?>()
        let during = window(90, 300, resetIn: 600)
        let retried = window(15, 300, resetIn: 600)
        answers.append(.init(windows: [during], plan: .plus))
        answers.append(.init(windows: [retried], plan: .pro))
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in
                if credential.values.first == "token-old" {
                    _ = credential.removeFirst()
                    credential.append("token-new")
                }
                return answers.removeFirst() ?? nil
            },
            fingerprint: { $0 == ".codex/auth.json" ? credential.values.first : nil })
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows([retried]), observedAt: now))
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
        XCTAssertNil(answers.removeFirst() ?? nil, "both reads were used")
    }

    /// A failed status check proves nothing about the sign-in: the live plan
    /// stays. Only signed out (or a missing CLI) forgets it.
    func testAFailedStatusCheckKeepsTheLivePlan() async {
        let statuses = LockedList<(Int32, String)?>()
        statuses.append(nil)
        statuses.append((0, "unexpected wording"))
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in
                .init(windows: [UsageWindow(validatedPercent: 12, windowMinutes: 300)!], plan: .pro)
            },
            slowStatus: { name in name == "codex" ? (statuses.removeFirst() ?? nil) : nil })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .checkFailed)
        // Within the minute Codex is not asked again; the plan must survive.
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
    }

    func testCodexLiveReadNeedsASignedInCodex() async {
        let calls = LockedList<String>()
        let model = makeModel(
            status: ["codex": (1, "Not logged in")],
            codexLive: { path in
                calls.append(path); return nil
            })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .notConnected)
        XCTAssertEqual(calls.values, [], "no app-server without a sign-in")
    }

    /// A slow read whose pass was superseded never overwrites the newer pass.
    func testASlowLiveReadNeverOverwritesANewerPass() async {
        let gate = LiveGate()
        let old = [window(90, 300, resetIn: 600)]
        let fresh = [window(10, 300, resetIn: 600)]
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codexLive: { _ in
                if await gate.firstCallWaits() { return .init(windows: old, plan: nil) }
                return .init(windows: fresh, plan: nil)
            })
        let slow = Task { await model.performRefresh(force: true) }
        await waitUntil { gate.entered }
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(fresh), observedAt: now))
        gate.release()
        await slow.value
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows(fresh), observedAt: now))
    }

    /// codex-cli 0.159.2 prints its status on stderr; stdout stays empty.
    /// Plan and windows come from one pass over Codex's logs per check, and
    /// the logs are not read at all while a live sample exists and the
    /// sign-in mode needs no plan.
    func testCodexLogsAreReadOncePerCheck() async throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 19, windowMinutes: 300, resetsAt: now.addingTimeInterval(900)))
        let reads = ReadCounter()
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codexPlan: (.pro, now.addingTimeInterval(-60)),
            codexLogWindows: ([window], now.addingTimeInterval(-120)),
            codexLogReads: reads,
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)])
        await model.performRefresh(force: true)
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
        XCTAssertEqual(
            model.account(id: "codex")?.quota,
            .current(.windows([window]), observedAt: now.addingTimeInterval(-120)))

        let liveReads = ReadCounter()
        let live = makeModel(
            status: ["codex": (0, "Logged in using an API key")],
            codex: ([window], now.addingTimeInterval(-30)), codexLogReads: liveReads)
        await live.performRefresh(force: true)
        XCTAssertEqual(liveReads.count, 0)
    }

    func testCodexAccountRotationDuringLogReadDiscardsTheOldReport() async {
        for (status, expected, reads) in [
            ("Logged in using ChatGPT", AccountQuotaState.noRecentValue, 1),
            ("Logged in using an API key", .notProvided, 0),
        ] {
            let generation = LockedList<String>()
            generation.append("first")
            let stamp = now.addingTimeInterval(-30)
            let model = makeModel(
                status: ["codex": (0, status)],
                codexPlan: (.pro, stamp),
                codexLogWindows: ([window(19, 300, resetIn: 900)], stamp),
                duringCodexLogRead: { generation.append("second") },
                fileModified: [AccountsModel.codexCredentialPath: now.addingTimeInterval(-600)],
                fingerprint: { _ in generation.values.last })
            await model.performRefresh(force: true)
            XCTAssertEqual(model.account(id: "codex")?.quota, expected)
            XCTAssertEqual(generation.values.count - 1, reads)
            XCTAssertNotEqual(model.account(id: "codex")?.cliSignIn, .signedIn(plan: CodexPlan.pro.label))
        }
    }

    func testCodexRotationDuringSecondReadAlsoClearsTheDisplayedValue() async {
        let generation = LockedList<Int>()
        let stamp = now.addingTimeInterval(-30)
        let sample = window(19, 300, resetIn: 900)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codexPlan: (.pro, stamp),
            codexLogWindows: ([sample], stamp),
            duringCodexLogRead: { generation.append(1) },
            fileModified: [AccountsModel.codexCredentialPath: now.addingTimeInterval(-600)],
            fingerprint: { _ in generation.values.count < 2 ? "first" : "second" })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows([sample]), observedAt: stamp))
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
        XCTAssertEqual(model.account(id: "codex")?.cliSignIn, .signedIn(plan: "ChatGPT"))
    }

    func testCodexRotationWithPreservedTimestampRejectsAnOldOpenRollout() async {
        let generation = LockedList<Int>()
        let stamp = now.addingTimeInterval(-30)
        let sample = window(19, 300, resetIn: 900)
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codex: ([sample], stamp), codexPlan: (.pro, stamp),
            fileModified: [AccountsModel.codexCredentialPath: now.addingTimeInterval(-600)],
            fingerprint: { _ in generation.values.isEmpty ? "first" : "second" })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows([sample]), observedAt: stamp))
        generation.append(1)
        for _ in 0..<2 {
            await model.performRefresh(force: true)
            XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
            XCTAssertEqual(model.account(id: "codex")?.cliSignIn, .signedIn(plan: "ChatGPT"))
        }
    }

    func testCodexRestoredSignInCannotMoveTheAccountBoundaryBackwards() async {
        for offset in [Optional(-70.0), -40.0, nil] {
            let world = LiveWorld(files: [], status: ["codex": (0, "Logged in using ChatGPT")])
            let path = AccountsModel.codexCredentialPath
            world.modified[path] = now.addingTimeInterval(-50)
            let stamp = now.addingTimeInterval(-30)
            let sample = window(19, 300, resetIn: 900)
            let model = makeModel(codex: ([sample], stamp), codexPlan: (.pro, stamp), world: world)
            await model.performRefresh(force: true)
            XCTAssertEqual(model.account(id: "codex")?.quota, .current(.windows([sample]), observedAt: stamp))
            world.modified[path] = offset.map { now.addingTimeInterval($0) }
            await model.performRefresh(force: true)
            XCTAssertEqual(model.account(id: "codex")?.quota, .noRecentValue)
            XCTAssertEqual(model.account(id: "codex")?.cliSignIn, .signedIn(plan: "ChatGPT"))
        }
    }

    func testCodexAnsweringOnStderrIsSignedIn() async {
        let model = makeModel(
            status: ["codex": (0, "")],
            stderr: ["codex": "Logged in using ChatGPT\n"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "ChatGPT"))
    }

    /// The ChatGPT plan Codex wrote to its logs replaces the sign-in mode,
    /// but only when Codex reported it after its credential file was last
    /// written (stat only): an older report may belong to another account.
    func testCodexPlanNeedsAReportNewerThanTheSignIn() async {
        let signedInAt = now.addingTimeInterval(-3_600)
        func plan(
            _ reported: (plan: CodexPlan?, observedAt: Date)?,
            credential: Date? = signedInAt,
            status: String = "Logged in using ChatGPT"
        ) async -> AccountSignInState? {
            let model = makeModel(
                status: ["codex": (0, status)], codexPlan: reported,
                fileModified: credential.map { [".codex/auth.json": $0] } ?? [:])
            await model.performRefresh(force: true)
            return model.account(id: "codex")?.signIn
        }
        let newer = now.addingTimeInterval(-60)
        let older = now.addingTimeInterval(-7_200)
        var result = await plan((.pro, newer))
        XCTAssertEqual(result, .signedIn(plan: "Pro"))
        result = await plan((.pro, older))
        XCTAssertEqual(result, .signedIn(plan: "ChatGPT"), "plan from before the sign-in")
        result = await plan((.pro, newer), credential: nil)
        XCTAssertEqual(result, .signedIn(plan: "ChatGPT"), "no credential time, no plan")
        result = await plan((nil, newer))
        XCTAssertEqual(result, .signedIn(plan: "ChatGPT"), "unknown plan shows no label")
        result = await plan(nil)
        XCTAssertEqual(result, .signedIn(plan: "ChatGPT"))
        result = await plan((.pro, newer), status: "Logged in using an API key")
        XCTAssertEqual(result, .signedIn(plan: "API-Schlüssel"), "API key mode has no plan")
    }

    /// Codex's live answer carries the plan too. It competes with the logs'
    /// plan by age and obeys the same newer-than-sign-in rule.
    func testCodexLivePlanFollowsTheNewerThanSignInRule() async {
        let live = CodexAppServerQuota.Reading(
            windows: [UsageWindow(validatedPercent: 12, windowMinutes: 300)!], plan: .pro)
        let signedInAt = now.addingTimeInterval(-3_600)
        func signIn(credential: Date?, refreshes: Int = 1) async -> (AccountSignInState?, Int) {
            let calls = LockedList<String>()
            let model = makeModel(
                status: ["codex": (0, "Logged in using ChatGPT")],
                codexPlan: (.plus, now.addingTimeInterval(-60)),
                fileModified: credential.map { [".codex/auth.json": $0] } ?? [:],
                codexLive: { path in
                    calls.append(path); return live
                })
            await model.performRefresh(force: true)
            for _ in 1..<max(refreshes, 1) { await model.performRefresh(force: false) }
            return (model.account(id: "codex")?.signIn, calls.values.count)
        }
        var result = await signIn(credential: signedInAt)
        XCTAssertEqual(result.0, .signedIn(plan: "Pro"), "live answer is newer than the logs' plan")
        result = await signIn(credential: signedInAt, refreshes: 2)
        XCTAssertEqual(result.0, .signedIn(plan: "Pro"), "throttled refresh keeps the live plan")
        XCTAssertEqual(result.1, 1, "no second live read within a minute")
        result = await signIn(credential: nil)
        XCTAssertEqual(result.0, .signedIn(plan: "ChatGPT"), "no credential time, no plan")
        result = await signIn(credential: now.addingTimeInterval(10))
        XCTAssertEqual(result.0, .signedIn(plan: "ChatGPT"), "sign-in is newer than the live answer")
    }

    /// A newer live answer without an allowlisted plan beats an older known
    /// plan, from the logs or from an earlier live answer, and the sign-in
    /// reads "ChatGPT" again.
    func testANewerUnknownLivePlanBeatsAnOlderKnownOne() async {
        let windows = [UsageWindow(validatedPercent: 12, windowMinutes: 300)!]
        let fromLogs = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            codexPlan: (.plus, now.addingTimeInterval(-60)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in .init(windows: windows, plan: nil) })
        await fromLogs.performRefresh(force: true)
        XCTAssertEqual(
            fromLogs.account(id: "codex")?.signIn, .signedIn(plan: "ChatGPT"),
            "the logs' older Plus does not come back")

        let answers = LockedList<CodexAppServerQuota.Reading?>()
        answers.append(.init(windows: windows, plan: .pro))
        answers.append(.init(windows: windows, plan: nil))
        let fromLive = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in answers.removeFirst() ?? nil })
        await fromLive.performRefresh(force: true)
        XCTAssertEqual(fromLive.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
        await fromLive.performRefresh(force: true)
        XCTAssertEqual(
            fromLive.account(id: "codex")?.signIn, .signedIn(plan: "ChatGPT"),
            "the earlier live Pro is not kept")
    }

    /// A status check whose pass was superseded must not wipe the live plan a
    /// newer pass learned.
    func testASupersededSignedOutStatusKeepsTheNewerLivePlan() async {
        let gate = LiveGate()
        let model = makeModel(
            status: ["codex": (0, "Logged in using ChatGPT")],
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in
                .init(windows: [UsageWindow(validatedPercent: 12, windowMinutes: 300)!], plan: .pro)
            },
            slowStatus: { name in
                guard name == "codex", await gate.firstCallWaits() else { return nil }
                return (1, "Not logged in")
            })
        let stale = Task { await model.performRefresh(force: true) }
        await waitUntil { gate.entered }
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
        gate.release()
        await stale.value
        // Within the minute Codex is not asked again; the plan must survive.
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "Pro"))
    }

    func testCodexLivePlanNeverRelabelsAnAPIKeySignIn() async {
        let model = makeModel(
            status: ["codex": (0, "Logged in using an API key")],
            codexPlan: (.plus, now.addingTimeInterval(-60)),
            fileModified: [".codex/auth.json": now.addingTimeInterval(-3_600)],
            codexLive: { _ in
                .init(windows: [UsageWindow(validatedPercent: 12, windowMinutes: 300)!], plan: .pro)
            })
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "API-Schlüssel"))
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "API-Schlüssel"))
    }

    /// MiMo is checked with its own status command. Its answer names the
    /// account's user id; only "signed in" survives, the id reaches no state,
    /// row text, overview text or message.
    func testMimoWhoamiIsTheStatusAndItsUserIDGoesNowhere() async throws {
        let uid = "8217364519"
        let world = LiveWorld(
            files: [],
            status: [
                "mimo": (0, "┌  Current user\n│\n●  Provider: MiMo\n│\n●  User ID: \(uid)\n└\n")
            ])
        let model = makeModel(executables: ["mimo"], world: world)
        await model.performRefresh(force: true)
        XCTAssertEqual(world.statusArguments["mimo"], ["providers", "whoami", "--pure"])
        let account = try XCTUnwrap(model.account(id: "mimo"))
        XCTAssertEqual(account.signIn, .signedIn(plan: nil))
        XCTAssertEqual(account.quota, .notProvided)
        let rows = ProviderSettingsProjection.rows(accounts: model.accounts, integrations: [])
        let overview = UsageOverviewPresenter.content(
            accounts: model.accounts.map { ($0.descriptor, $0.signIn, $0.quota) }, now: now)
        let shown = [
            String(describing: model.accounts), String(describing: rows),
            String(describing: overview), model.lastActionMessage ?? "",
            model.actionMessage(for: "mimo") ?? "",
        ].joined()
        XCTAssertFalse(shown.contains(uid))
        XCTAssertEqual(rows.first { $0.id == "mimo" }?.statusText, "Angemeldet")

        world.status["mimo"] = (0, "┌  Current user\n│\n■  Not logged in. Run `mimo auth login` to log in.\n")
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "mimo")?.signIn, .signedOut)
        world.status["mimo"] = (0, "something new")
        await model.performRefresh(force: true)
        XCTAssertEqual(
            model.account(id: "mimo")?.signIn, .checkFailed,
            "no fallback to the credential file")
    }

    /// A status command without a usable answer is a failed check, not an
    /// endless "Wird geprüft …" and never a guessed sign-in state.
    func testUnansweredStatusIsCheckFailed() async {
        let model = makeModel(status: [:])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .checkFailed)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .checkFailed)
        XCTAssertEqual(model.account(id: "claude")?.signIn.isConnected, false)
    }

    /// ADR-021 addendum: the numbers a provider wrote locally reach the Grok
    /// account (and only the account whose client provider the closure answers
    /// for), without touching its quota state.
    func testProviderFactsReachTheAccountAndLeaveTheQuotaStateAlone() async {
        let facts = UsageProviderFacts(
            totals: UsageTokenTotals(inputTokens: 10, outputTokens: 2), costUSD: 0.5)
        let asked = CallCounter()
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { $0 == ".grok/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                providerFacts: { providerID in
                    asked.increment()
                    return providerID == "grok" ? facts : nil
                },
                runLogin: { _, _, _, _ in .exited(0) }))
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "grok")?.providerFacts, facts)
        XCTAssertEqual(model.account(id: "grok")?.quota, .notProvided)
        XCTAssertNil(model.account(id: "claude")?.providerFacts)
        XCTAssertGreaterThan(asked.value, 1)
    }

    func testFailedCheckIsRetriedExactlyOnce() async throws {
        let calls = CallCounter()
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "claude" ? "/bin/claude" : nil },
                runStatus: { _, _ in
                    calls.increment(); return nil
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(0) },
                checkRetryDelay: 0))
        model.surfaceDidOpen()
        let deadline = Date().addingTimeInterval(5)
        while calls.value < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(calls.value, 2, "one check plus exactly one retry")
        XCTAssertEqual(model.account(id: "claude")?.signIn, .checkFailed)
    }

    /// Independent review 2026-10-01: a pass still running when the last
    /// surface closes must not schedule the retry afterwards (ADR-021).
    func testNoRetryIsScheduledAfterTheLastSurfaceClosed() async throws {
        let calls = CallCounter()
        let release = ReleaseFlag()
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "claude" ? "/bin/claude" : nil },
                runStatus: { _, _ in
                    calls.increment()
                    let until = Date().addingTimeInterval(2)
                    while !release.isSet, Date() < until {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    return nil
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(0) },
                checkRetryDelay: 0))
        model.surfaceDidOpen()
        let deadline = Date().addingTimeInterval(5)
        while calls.value < 1, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        model.surfaceDidClose()
        release.set()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(calls.value, 1, "no retry after the surface closed")
    }

    // MARK: Keychain read policy (plan P2)

    private func openRouterTransport() -> RoutingTransport {
        RoutingTransport([
            "/api/v1/key": .init(status: 200, body: Self.openRouterKeyBody),
            "/api/v1/credits": .init(status: 200, body: Self.openRouterCreditsBody),
        ])
    }

    /// After a rebuild the stored key reads "Zugriff nicht erlaubt": not
    /// missing, not signed out, no write, and the last shown figure stays.
    func testAnInaccessibleKeyIsNeitherMissingNorSignedOutAndKeepsTheFigure() async {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        let shown = model.account(id: "openrouter")?.quota
        guard case .current = shown else { return XCTFail("the first pass reads the figure") }

        secrets.locked = ["openrouter"]
        await model.performRefresh(force: true)
        let account = model.account(id: "openrouter")
        XCTAssertEqual(account?.signIn, .keyInaccessible)
        XCTAssertEqual(account?.signIn.isConnected, false)
        XCTAssertEqual(account?.isVerified, false)
        XCTAssertEqual(account?.quota, shown, "the last method facts stay")
        XCTAssertEqual(secrets.writes, [], "a failed read never writes or deletes")
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-test")
        let row = ProviderSettingsProjection.rows(accounts: model.accounts, integrations: [])
            .first { $0.id == "openrouter" }
        XCTAssertEqual(row?.statusText, "Zugriff nicht erlaubt")
    }

    /// Missing, not allowed and any other failure stay three states.
    func testMissingInaccessibleAndFailedReadsStayApart() async {
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "deepseek": "sk-ds"],
            locked: ["openrouter"])
        secrets.broken = ["deepseek"]
        let model = makeModel(
            secrets: secrets, transport: openRouterTransport(),
            executables: ["claude", "codex", "grok", "kimi"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)
        XCTAssertEqual(model.account(id: "deepseek")?.signIn, .checkFailed)
        XCTAssertEqual(model.account(id: "kimi")?.signIn, .notCheckable)
        XCTAssertEqual(secrets.writes, [])
    }

    /// "Zugriff nicht erlaubt" is no failed check: no one-time retry is armed,
    /// so no automatic path reads the slot again.
    func testAnInaccessibleKeyArmsNoRetry() async throws {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .exited(0) },
                checkRetryDelay: 0))
        model.surfaceDidOpen()
        await waitUntil { model.account(id: "openrouter")?.signIn == .keyInaccessible }
        try await Task.sleep(nanoseconds: 300_000_000)
        model.surfaceDidClose()
        XCTAssertEqual(secrets.reads(of: "openrouter"), 1, "one read, no retry")
        XCTAssertFalse(model.accounts.contains { $0.signIn == .checkFailed })
    }

    /// Opening, the timer path, plain and forced refresh and saving never
    /// ask with a prompt; only "Zugriff erlauben …" does.
    func testOnlyTheAuthorizationActionReadsInteractively() async {
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "openrouter#admin": "sk-or-admin"],
            locked: ["openrouter", "openrouter#admin"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        model.surfaceDidOpen()
        await waitUntil { model.account(id: "openrouter")?.signIn == .keyInaccessible }
        model.surfaceDidClose()
        await model.performRefresh(force: false)
        await model.performRefresh(force: true)
        _ = await model.saveAPIKey("sk-ds", for: "deepseek")
        XCTAssertFalse(secrets.reads.isEmpty)
        XCTAssertTrue(
            secrets.reads.allSatisfy { $0.policy == .noninteractive },
            "no automatic or ordinary path may prompt")
        XCTAssertEqual(model.account(id: "openrouter")?.organization, .inaccessible)

        let before = secrets.reads.count
        await model.authorizeKeychainAccess(for: "openrouter")
        let interactive = secrets.reads.dropFirst(before).filter { $0.policy == .interactive }
        XCTAssertEqual(
            interactive.map(\.item).sorted(), ["openrouter", "openrouter#admin"],
            "one prompt per inaccessible slot")
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        if case .current = model.account(id: "openrouter")?.organization {
        } else {
            XCTFail("the authorized admin key reads the organization figure")
        }
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Zugriff erlaubt.")
        XCTAssertEqual(
            secrets.writes.filter { $0.contains("openrouter") }.sorted(),
            ["set openrouter", "set openrouter#admin"],
            "authorized secrets are re-saved under the current signature so noninteractive refreshes succeed")
    }

    /// The prompt can stay open for minutes; the read that waits on it must
    /// not hold the main actor, or the menu bar and panel freeze meanwhile.
    func testTheInteractiveReadRunsOffTheMainThread() async {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)

        await model.authorizeKeychainAccess(for: "openrouter")
        XCTAssertEqual(secrets.interactiveReadsOnMainThread, [false])
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
    }

    /// The read no longer holds the main actor, so a second „Zugriff
    /// erlauben" click can arrive while the first prompt is still open. It
    /// must not queue a second prompt for the same account.
    func testARepeatedAuthorizationWhileThePromptIsOpenAsksOnce() async throws {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        let gate = DispatchSemaphore(value: 0)
        secrets.interactiveGate = gate

        let first = Task { await model.authorizeKeychainAccess(for: "openrouter") }
        let deadline = Date().addingTimeInterval(5)
        while secrets.interactiveReadsOnMainThread.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(secrets.interactiveReadsOnMainThread.count, 1, "the first prompt is open")
        let second = Task { await model.authorizeKeychainAccess(for: "openrouter") }
        try await Task.sleep(nanoseconds: 100_000_000)
        // Two releases, so a second prompt (the defect) cannot hang the test.
        gate.signal()
        gate.signal()
        await first.value
        await second.value

        XCTAssertEqual(secrets.interactiveReadsOnMainThread.count, 1)
        XCTAssertEqual(secrets.reads.filter { $0.policy == .interactive }.count, 1)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
    }

    /// The open prompt holds the store's lock, so a pass started meanwhile
    /// must not read the Keychain from the main actor: it waits for the
    /// answer instead of freezing the app, then runs.
    func testARefreshWhileThePromptIsOpenWaitsForTheAnswer() async throws {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        let gate = DispatchSemaphore(value: 0)
        secrets.interactiveGate = gate

        let authorization = Task { await model.authorizeKeychainAccess(for: "openrouter") }
        let deadline = Date().addingTimeInterval(5)
        while secrets.interactiveReadsOnMainThread.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(secrets.interactiveReadsOnMainThread.count, 1, "the prompt is open")
        let readsBefore = secrets.reads.count
        let refresh = Task { await model.performRefresh(force: true) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(secrets.reads.count, readsBefore, "no Keychain read while the prompt is open")

        gate.signal()
        await authorization.value
        await refresh.value
        XCTAssertGreaterThan(
            secrets.reads.filter { $0.policy == .noninteractive }.count, readsBefore,
            "the pass runs once the prompt is answered")
        // Re-saving under the current signature unlocks the item before the
        // queued noninteractive pass runs, so focus-return refreshes keep it
        // signed in even after a one-time "Allow" (2026-11-25).
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
    }

    /// Starts „Zugriff erlauben …“ for the locked OpenRouter key and returns
    /// once its prompt is open; the returned gate answers it.
    private func openOpenRouterPrompt(
        _ model: AccountsModel, _ secrets: RecordingSecretStore
    ) async throws -> (authorization: Task<Void, Never>, gate: DispatchSemaphore) {
        await model.performRefresh(force: true)
        let gate = DispatchSemaphore(value: 0)
        secrets.interactiveGate = gate
        let authorization = Task { await model.authorizeKeychainAccess(for: "openrouter") }
        let deadline = Date().addingTimeInterval(5)
        while secrets.interactiveReadsOnMainThread.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(secrets.interactiveReadsOnMainThread.count, 1, "the prompt is open")
        return (authorization, gate)
    }

    /// Removals call the Keychain synchronously, so while a prompt is open
    /// they are refused with a message instead of freezing the app.
    func testRemovalsWhileThePromptIsOpenAreRefused() async throws {
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "openrouter#admin": "sk-or-admin", "cursor": "sk-cursor"],
            locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        let (authorization, gate) = try await openOpenRouterPrompt(model, secrets)

        model.removeAPIKey(for: "openrouter")
        XCTAssertEqual(
            model.lastActionMessage, "OpenRouter: Erst den offenen Schlüsselbund-Dialog beantworten.")
        model.removeOrganizationKey(for: "openrouter")
        XCTAssertEqual(
            model.lastActionMessage, "OpenRouter: Erst den offenen Schlüsselbund-Dialog beantworten.")
        model.removeUnsupportedKey(for: "gemini")
        XCTAssertEqual(
            model.lastActionMessage.map { $0.hasSuffix(": Erst den offenen Schlüsselbund-Dialog beantworten.") },
            true)
        XCTAssertEqual(secrets.writes, [])

        gate.signal()
        await authorization.value
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-test")
        XCTAssertEqual(secrets.stored("openrouter#admin"), "sk-or-admin")
        XCTAssertEqual(secrets.stored("cursor"), "sk-cursor")
    }

    /// A save may carry a key that exists nowhere else, like the one a
    /// browser sign-in just issued, so while a prompt is open it says that
    /// it waits and stores the key once the prompt is answered.
    func testSavesWhileThePromptIsOpenWaitForTheAnswer() async throws {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        let (authorization, gate) = try await openOpenRouterPrompt(model, secrets)

        let saveKey = Task { await model.saveAPIKey("sk-or-other", for: "openrouter") }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(
            model.lastActionMessage, "OpenRouter: Wartet auf den offenen Schlüsselbund-Dialog …")
        let saveAdmin = Task { await model.saveOrganizationKey("sk-or-admin", for: "openrouter") }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(secrets.writes, [], "nothing is written while the prompt is open")

        gate.signal()
        await authorization.value
        let savedKey = await saveKey.value
        let savedAdmin = await saveAdmin.value
        XCTAssertTrue(savedKey)
        XCTAssertTrue(savedAdmin)
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-other")
        XCTAssertEqual(secrets.stored("openrouter#admin"), "sk-or-admin")
    }

    /// The hand-over reads the stored key, so it waits for an open prompt
    /// too and hands the key over once the prompt is answered.
    func testAHandOverWhileThePromptIsOpenWaitsForTheAnswer() async throws {
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "codex#key": "sk-oai-handover"], locked: ["openrouter"])
        let model = makeModel(
            secrets: secrets, status: ["codex": (1, "Not logged in")],
            statusAfterHandOver: ["codex": (0, "Logged in using an API key")])
        let (authorization, gate) = try await openOpenRouterPrompt(model, secrets)

        let handOver = Task {
            await model.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(
            model.actionMessage(for: "codex"), "Codex: Wartet auf den offenen Schlüsselbund-Dialog …")
        XCTAssertEqual(handOvers.count, 0)

        gate.signal()
        await authorization.value
        let ran = await handOver.value
        XCTAssertTrue(ran)
        XCTAssertEqual(handOvers.first?.payload, Data("sk-oai-handover\n".utf8))
    }

    /// The other half of the gate: a prompt asked for while a pass is in
    /// flight opens only after the pass, and says that it waits.
    func testAPromptWaitsForARunningPass() async throws {
        let transport = GateTransport()
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "openrouter#admin": "sk-or-admin"],
            locked: ["openrouter#admin"])
        let model = makeModel(secrets: secrets, transport: transport)
        let first = Task { await model.performRefresh(force: true) }
        await waitUntil { transport.callCount >= 1 }
        transport.releaseOne()
        await first.value
        XCTAssertEqual(model.account(id: "openrouter")?.organization, .inaccessible)

        let pass = Task { await model.performRefresh(force: true) }
        await waitUntil { transport.callCount >= 2 }
        let authorization = Task { await model.authorizeKeychainAccess(for: "openrouter") }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(secrets.interactiveReadsOnMainThread.isEmpty, "no prompt while the pass runs")
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Wartet auf die laufende Prüfung …")

        // Releases the pass and every request the authorization's recheck sends.
        let releaser = Task {
            while !Task.isCancelled {
                transport.releaseOne()
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        await pass.value
        await authorization.value
        releaser.cancel()
        XCTAssertEqual(secrets.interactiveReadsOnMainThread, [false])
        XCTAssertEqual(secrets.reads.filter { $0.policy == .interactive }.map(\.item), ["openrouter#admin"])
    }

    /// A cancelled prompt changes nothing; a later, deliberate attempt that
    /// is allowed reads the same, untouched item.
    func testACancelledAuthorizationLeavesTheItemAndALaterRetryReadsIt() async {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)

        secrets.interactiveAnswer["openrouter"] = .inaccessible
        await model.authorizeKeychainAccess(for: "openrouter")
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)
        XCTAssertEqual(
            model.lastActionMessage,
            "OpenRouter: Zugriff nicht erlaubt. Der Schlüssel bleibt unverändert.")
        XCTAssertEqual(secrets.writes, [])
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-test")

        secrets.interactiveAnswer["openrouter"] = nil
        await model.authorizeKeychainAccess(for: "openrouter")
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(
            secrets.writes, ["set openrouter"],
            "a granted authorization re-saves the item under the current signature")
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-test")
        XCTAssertEqual(secrets.reads.filter { $0.policy == .interactive }.count, 2)
    }

    /// The key was removed elsewhere between the pass and the click: the
    /// action says so instead of "Zugriff erlaubt.", and the account reads
    /// as having no key, as any missing item does.
    func testAuthorizingAKeyThatIsGoneSaysItIsGone() async {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"], locked: ["openrouter"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)

        secrets.interactiveAnswer["openrouter"] = .missing
        await model.authorizeKeychainAccess(for: "openrouter")
        XCTAssertEqual(
            model.lastActionMessage,
            "OpenRouter: Der Schlüssel ist nicht mehr vorhanden.")
        XCTAssertNotEqual(model.account(id: "openrouter")?.signIn, .keyInaccessible)
        XCTAssertNotEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(secrets.writes, [], "the action never writes or deletes")
    }

    /// Plan P2: a key that reads „Zugriff nicht erlaubt“ is still a stored
    /// key, so its provider keeps its row in the hover-usage picker.
    func testAnInaccessibleKeyKeepsItsHoverUsageRow() async {
        let secrets = RecordingSecretStore(
            ["deepseek": "sk-ds", "kimi": "sk-kimi"],
            locked: ["kimi"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "kimi")?.signIn, .keyInaccessible)
        let ids = AccountsModel.storedKeyProviderIDs(model.accounts)
        XCTAssertEqual(ids, ["deepseek", "kimi-code"])
        let rows = SettingsModel.hoverUsageProviders(
            sessionProviderIDs: [],
            keyStoredProviderIDs: ids)
        XCTAssertTrue(rows.contains { $0.id == "kimi-code" }, "the row does not vanish")
    }

    /// The authorization action does nothing for an account whose key reads.
    func testAuthorizingAReadableAccountAsksNothing() async {
        let secrets = RecordingSecretStore(["openrouter": "sk-or-test"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        await model.authorizeKeychainAccess(for: "openrouter")
        XCTAssertFalse(secrets.reads.contains { $0.policy == .interactive })
    }

    /// One read per slot per pass, whatever reads the slot within it.
    func testEachSlotIsReadAtMostOncePerPass() async {
        let secrets = RecordingSecretStore([
            "openrouter": "sk-or-test", "openrouter#admin": "sk-or-admin",
            "grok#admin": "xai-admin", "grok#admin.team": "team-1",
        ])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        let perItem = Dictionary(grouping: secrets.reads, by: \.item).mapValues(\.count)
        XCTAssertFalse(perItem.isEmpty)
        XCTAssertEqual(perItem.values.max(), 1, "reads per item: \(perItem)")
        await model.performRefresh(force: true)
        let second = Dictionary(grouping: secrets.reads, by: \.item).mapValues(\.count)
        XCTAssertEqual(second.values.max(), 2, "each pass reads afresh: \(second)")
    }

    /// An inaccessible admin key keeps the default method and shows the
    /// organization method as present but not allowed.
    func testAnInaccessibleAdminKeyIsNotReportedMissing() async {
        let secrets = RecordingSecretStore(
            ["openrouter": "sk-or-test", "openrouter#admin": "sk-or-admin"],
            locked: ["openrouter#admin"])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "openrouter")?.organization, .inaccessible)
        let row = ProviderSettingsProjection.rows(accounts: model.accounts, integrations: [])
            .first { $0.id == "openrouter" }
        XCTAssertEqual(row?.organizationText, "Organisation: Zugriff nicht erlaubt")
        XCTAssertEqual(secrets.writes, [])
    }

    func testCredentialFileIsFoundButGrokHasNoOfficialQuota() async {
        let model = makeModel(files: [".grok/auth.json"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "grok")?.signIn, .credentialFound)
        XCTAssertEqual(model.account(id: "grok")?.quota, .notProvided)
    }

    // MARK: Qwen: stored key first, the old OAuth cache only as a fallback

    /// A stored AISM key wins and reads exactly as before, even when Qwen's
    /// old OAuth cache is still on disk.
    func testAStoredQwenKeyWinsOverTheOldOAuthCache() async {
        let model = makeModel(
            secrets: InMemorySecretStore(["qwen": "sk-qwen-test"]),
            files: [".qwen/oauth_creds.json"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "qwen")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "qwen")?.quota, .notProvided)
    }

    /// Without a key, the cache of the free tier discontinued on 2026-04-15
    /// is named, not counted as a sign-in, and never verified.
    func testTheOldQwenOAuthCacheWithoutAKeyIsALegacyLoginOnly() async {
        let model = makeModel(files: [".qwen/oauth_creds.json"])
        await model.performRefresh(force: true)
        let qwen = model.account(id: "qwen")
        XCTAssertEqual(qwen?.signIn, .legacyCredentialFound)
        XCTAssertEqual(qwen?.signIn.isConnected, false)
        XCTAssertEqual(qwen?.isVerified, false)
        XCTAssertEqual(qwen?.quota, .notConnected)
    }

    /// Qwen signs in only inside its own TUI (`/auth`) and documents no
    /// status command: without a key or the old cache AISM cannot tell.
    func testQwenWithoutKeyOrOAuthCacheIsNotCheckable() async {
        let model = makeModel(executables: ["qwen"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "qwen")?.signIn, .notCheckable)
        XCTAssertEqual(model.account(id: "qwen")?.quota, .notConnected)
    }

    /// Plan F8 amendment: a Terminal-login client that is not installed
    /// reads as missing, so no "Anmeldung nicht prüfbar" card appears for a
    /// program the Mac does not have. A stored key still counts on its own.
    func testAnUninstalledTerminalClientWithoutACheckIsMissing() async {
        let model = makeModel(
            secrets: InMemorySecretStore(["mistral": "sk-mistral"]), executables: [])
        await model.performRefresh(force: true)
        for id in ["qwen", "kimi"] {
            XCTAssertEqual(model.account(id: id)?.signIn, .clientMissing, id)
        }
        XCTAssertEqual(model.account(id: "mistral")?.cliSignIn, .clientMissing)
        XCTAssertEqual(model.account(id: "mistral")?.signIn, .keyStored, "the key is its own method")
    }

    /// Removing the key falls back to the discontinued OAuth cache only when
    /// `qwen` is missing; when `qwen` is installed, the account stays
    /// `.notCheckable` rather than being suppressed under "Nicht angemeldet".
    func testRemovingTheQwenKeyFallsBackToTheOldOAuthCache() async {
        let missingSecrets = InMemorySecretStore(["qwen": "sk-qwen-test"])
        let missingModel = makeModel(
            secrets: missingSecrets, executables: ["claude", "codex", "grok"],
            files: [".qwen/oauth_creds.json"])
        await missingModel.performRefresh(force: true)
        missingModel.removeAPIKey(for: "qwen")
        XCTAssertNil(try? missingSecrets.secret(for: "qwen"))
        XCTAssertEqual(missingModel.account(id: "qwen")?.signIn, .legacyCredentialFound)
        XCTAssertEqual(missingModel.account(id: "qwen")?.quota, .notConnected)

        let installedSecrets = InMemorySecretStore(["qwen": "sk-qwen-test"])
        let installedModel = makeModel(
            secrets: installedSecrets, executables: ["qwen"],
            files: [".qwen/oauth_creds.json"])
        await installedModel.performRefresh(force: true)
        installedModel.removeAPIKey(for: "qwen")
        XCTAssertNil(try? installedSecrets.secret(for: "qwen"))
        XCTAssertEqual(installedModel.account(id: "qwen")?.signIn, .notCheckable)
        XCTAssertEqual(installedModel.account(id: "qwen")?.quota, .notConnected)
    }

    /// Task 4: an installed `qwen` CLI stays `.notCheckable` even when a
    /// pre-April-2026 `.qwen/oauth_creds.json` file sits on disk.
    func testInstalledQwenIsNotSuppressedByLegacyOAuthCache() async {
        let model = makeModel(executables: ["qwen"], files: [".qwen/oauth_creds.json"])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "qwen")?.signIn, .notCheckable)
    }

    /// The cache is only asked whether it exists, and only when no key is
    /// stored: no fingerprint, no stat, no read of its contents.
    func testTheQwenCheckAsksOnlyWhetherTheCacheExists() async {
        final class Calls: @unchecked Sendable { var paths: [String] = [] }
        let exists = Calls()
        let metadata = Calls()
        func model(_ secrets: InMemorySecretStore) -> AccountsModel {
            AccountsModel(
                environment: .init(
                    secrets: secrets,
                    fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                    executablePath: { _ in nil },
                    runStatus: { _, _ in nil },
                    homeFileExists: {
                        exists.paths.append($0); return $0 == ".qwen/oauth_creds.json"
                    },
                    homeFileFingerprint: {
                        metadata.paths.append($0); return nil
                    },
                    claudeSnapshot: { nil },
                    codexWindows: { nil },
                    homeFileModified: {
                        metadata.paths.append($0); return nil
                    },
                    runLogin: { _, _, _, _ in .launchFailed }))
        }
        let keyed = model(InMemorySecretStore(["qwen": "sk-qwen-test"]))
        await keyed.performRefresh(force: true)
        XCTAssertFalse(
            exists.paths.contains(".qwen/oauth_creds.json"),
            "a stored key needs no look at the cache")
        let keyless = model(InMemorySecretStore())
        await keyless.performRefresh(force: true)
        XCTAssertEqual(keyless.account(id: "qwen")?.signIn, .legacyCredentialFound)
        XCTAssertTrue(exists.paths.contains(".qwen/oauth_creds.json"))
        XCTAssertFalse(
            metadata.paths.contains { $0.hasPrefix(".qwen/") },
            "existence only: \(metadata.paths)")
    }

    func testSavingAKeyFetchesTheBalanceAndRemovingItDisconnects() async {
        let secrets = InMemorySecretStore()
        let transport = FixedTransport()
        let model = makeModel(secrets: secrets, transport: transport)
        let saved = await model.saveAPIKey("sk-or-test", for: "openrouter")
        XCTAssertTrue(saved)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(
            model.account(id: "openrouter")?.quota,
            .current(
                .creditLimit(
                    limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                    resetPeriod: .monthly), observedAt: now))
        XCTAssertEqual(transport.calls, 1)

        // A second refresh within the interval does not ask again.
        await model.performRefresh(force: false)
        XCTAssertEqual(transport.calls, 1)

        model.removeAPIKey(for: "openrouter")
        XCTAssertNil(try secrets.secret(for: "openrouter"))
        XCTAssertEqual(model.account(id: "openrouter")?.quota, .notConnected)
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Schlüssel entfernt.")
    }

    // MARK: Organization method (ADR-021 amendment, P4)

    private static let openRouterKeyBody =
        #"{"data":{"limit":20,"limit_remaining":7.15,"limit_reset":"monthly","usage":99,"usage_monthly":12.85}}"#
    private static let openRouterCreditsBody = #"{"data":{"total_credits":50,"total_usage":12.5}}"#
    private static let anthropicCostBody =
        #"{"data":[{"starting_at":"2027-01-01T00:00:00Z","ending_at":"2027-01-02T00:00:00Z","#
        + #""results":[{"currency":"USD","amount":"1250"}]}],"has_more":false,"next_page":null}"#
    private static let xaiBalanceBody = #"{"total":{"val":"-1050"}}"#

    private func money(_ amount: Double) -> AccountMoney { AccountMoney(amount: amount, currency: "USD")! }

    /// The admin key lives in its own slot, is checked right away, and the
    /// default method (the inference key and its limit) does not notice.
    func testSavingAnAdminKeyReadsTheOrganizationFigureBesideTheDefaultMethod() async {
        let secrets = InMemorySecretStore(["openrouter": "sk-or-test"])
        let transport = RoutingTransport([
            "/api/v1/key": .init(status: 200, body: Self.openRouterKeyBody),
            "/api/v1/credits": .init(status: 200, body: Self.openRouterCreditsBody),
        ])
        let model = makeModel(secrets: secrets, transport: transport)
        await model.performRefresh(force: true)
        XCTAssertNil(model.account(id: "openrouter")?.organization, "no admin key, no state")
        let defaultQuota = model.account(id: "openrouter")?.quota
        XCTAssertEqual(
            defaultQuota,
            .current(
                .creditLimit(
                    limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                    resetPeriod: .monthly), observedAt: now))

        let saved = await model.saveOrganizationKey("sk-or-admin", for: "openrouter")
        XCTAssertTrue(saved)
        XCTAssertEqual(try secrets.secret(for: "openrouter#admin"), "sk-or-admin")
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-test", "the default slot is untouched")
        XCTAssertEqual(
            model.account(id: "openrouter")?.organization,
            .current(
                .organizationCredits(purchased: money(50), used: money(12.5)), observedAt: now))
        XCTAssertEqual(model.account(id: "openrouter")?.quota, defaultQuota)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .keyStored)
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Admin-Schlüssel geprüft.")
        XCTAssertEqual(transport.requests(to: "/api/v1/credits"), 1)
        XCTAssertEqual(transport.requests.last?.authorization, .bearer("sk-or-admin"))

        // Within the interval the organization endpoint is not asked again.
        await model.performRefresh(force: false)
        XCTAssertEqual(transport.requests(to: "/api/v1/credits"), 1)
        await model.performRefresh(force: true)
        XCTAssertEqual(transport.requests(to: "/api/v1/credits"), 2)

        model.removeOrganizationKey(for: "openrouter")
        XCTAssertNil(try secrets.secret(for: "openrouter#admin"))
        XCTAssertEqual(try secrets.secret(for: "openrouter"), "sk-or-test")
        XCTAssertNil(model.account(id: "openrouter")?.organization)
        XCTAssertEqual(model.account(id: "openrouter")?.quota, defaultQuota)
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Admin-Schlüssel entfernt.")
    }

    /// A rejected or unpermitted admin key is the organization method's
    /// problem alone: the verified sign-in of the default method stays.
    func testARejectedAdminKeyNeverTouchesTheDefaultSignIn() async {
        let transport = RoutingTransport([
            "/v1/organizations/cost_report": .init(status: 401, body: "{}")
        ])
        let model = makeModel(transport: transport, status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"max"}"#)])
        await model.performRefresh(force: true)
        let signIn = model.account(id: "claude")?.signIn
        XCTAssertEqual(signIn, .signedIn(plan: "Max"))

        let saved1 = await model.saveOrganizationKey("sk-ant-admin01-x", for: "claude")
        XCTAssertTrue(saved1)
        XCTAssertEqual(model.account(id: "claude")?.organization, .unauthorized)
        XCTAssertEqual(model.account(id: "claude")?.signIn, signIn)
        XCTAssertTrue(model.account(id: "claude")?.isVerified ?? false)
        XCTAssertEqual(model.lastActionMessage, "Claude: Admin-Schlüssel gespeichert, vom Anbieter abgelehnt.")
        XCTAssertEqual(
            transport.requests.last?.authorization, .anthropicAPIKey("sk-ant-admin01-x"),
            "Anthropic takes the key in its own header, never as a bearer")

        transport.set("/v1/organizations/cost_report", .init(status: 403, body: "{}"))
        let saved2 = await model.saveOrganizationKey("sk-ant-admin01-y", for: "claude")
        XCTAssertTrue(saved2)
        XCTAssertEqual(model.account(id: "claude")?.organization, .forbidden)
        XCTAssertEqual(model.account(id: "claude")?.signIn, signIn)
        XCTAssertEqual(
            model.lastActionMessage,
            "Claude: Admin-Schlüssel gespeichert, ohne Berechtigung für diese Zahl.")

        transport.set("/v1/organizations/cost_report", .init(status: 200, body: Self.anthropicCostBody))
        let saved3 = await model.saveOrganizationKey("sk-ant-admin01-z", for: "claude")
        XCTAssertTrue(saved3)
        XCTAssertEqual(
            model.account(id: "claude")?.organization,
            .current(
                .organizationSpend(amount: money(12.5), from: Date(timeIntervalSince1970: 1_798_761_600), to: now),
                observedAt: now))
        XCTAssertEqual(model.lastActionMessage, "Claude: Admin-Schlüssel geprüft.")
    }

    /// A stored admin key is read on every pass like the default method,
    /// and a failed read releases the throttle.
    func testAStoredAdminKeyIsReadOnRefreshAndAFailureReleasesTheThrottle() async {
        let secrets = InMemorySecretStore(["codex#admin": "sk-admin-x"])
        let transport = RoutingTransport([
            "/v1/organization/costs": .init(status: 500, body: "")
        ])
        let model = makeModel(secrets: secrets, transport: transport, status: ["codex": (1, "Not logged in")])
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "codex")?.organization, .failed)
        XCTAssertEqual(
            model.account(id: "codex")?.signIn, .signedOut,
            "an admin key is no sign-in of the default method")
        XCTAssertEqual(model.account(id: "codex")?.quota, .notConnected)
        XCTAssertEqual(transport.requests(to: "/v1/organization/costs"), 1)

        transport.set(
            "/v1/organization/costs",
            .init(
                status: 200,
                body: #"{"data":[{"results":[{"amount":{"value":1.25,"currency":"usd"}}]}],"has_more":false}"#))
        await model.performRefresh(force: false)
        XCTAssertEqual(transport.requests(to: "/v1/organization/costs"), 2, "a failure is not throttled")
        XCTAssertEqual(
            model.account(id: "codex")?.organization,
            .current(
                .organizationSpend(amount: money(1.25), from: Date(timeIntervalSince1970: 1_798_761_600), to: now),
                observedAt: now))
        await model.performRefresh(force: false)
        XCTAssertEqual(transport.requests(to: "/v1/organization/costs"), 2, "a current value is")
        XCTAssertNil(model.account(id: "claude")?.organization)
    }

    /// xAI needs the team id beside the management key; it is validated
    /// before anything is stored and kept in its own slot.
    func testXAINeedsAValidTeamIDAndStoresItInItsOwnSlot() async {
        let secrets = InMemorySecretStore()
        let transport = RoutingTransport([
            "/v1/billing/teams/team-1/prepaid/balance": .init(status: 200, body: Self.xaiBalanceBody)
        ])
        let model = makeModel(secrets: secrets, transport: transport, executables: [])

        let saved4 = await model.saveOrganizationKey("xai-mgmt", teamID: "a/b", for: "grok")
        XCTAssertFalse(saved4)
        XCTAssertEqual(model.lastActionMessage, "Grok: Team-ID ungültig.")
        let saved5 = await model.saveOrganizationKey("xai-mgmt", for: "grok")
        XCTAssertFalse(saved5, "no team id at all")
        XCTAssertNil(try secrets.secret(for: "grok#admin"))
        XCTAssertNil(try secrets.secret(for: "grok#admin.team"))
        XCTAssertTrue(transport.requests.isEmpty)

        let signInBefore = model.account(id: "grok")?.signIn
        let saved6 = await model.saveOrganizationKey("xai-mgmt", teamID: " team-1 ", for: "grok")
        XCTAssertTrue(saved6)
        XCTAssertEqual(try secrets.secret(for: "grok#admin"), "xai-mgmt")
        XCTAssertEqual(try secrets.secret(for: "grok#admin.team"), "team-1")
        XCTAssertEqual(
            model.account(id: "grok")?.organization,
            .current(
                .organizationPrepaidBalance(money(10.5)), observedAt: now))
        XCTAssertEqual(model.account(id: "grok")?.signIn, signInBefore, "the default method is unchanged")
        XCTAssertEqual(
            transport.requests.last?.url.absoluteString,
            "https://management-api.x.ai/v1/billing/teams/team-1/prepaid/balance")

        model.removeOrganizationKey(for: "grok")
        XCTAssertNil(try secrets.secret(for: "grok#admin"))
        XCTAssertNil(try secrets.secret(for: "grok#admin.team"))
        XCTAssertNil(model.account(id: "grok")?.organization)
    }

    func testAccountsWithoutAnOrganizationSourceRefuseAnAdminKey() async {
        let secrets = InMemorySecretStore()
        let model = makeModel(secrets: secrets)
        let saved7 = await model.saveOrganizationKey("sk-x", for: "deepseek")
        XCTAssertFalse(saved7)
        XCTAssertNil(try secrets.secret(for: "deepseek#admin"))
        XCTAssertNil(model.lastActionMessage)
        model.removeOrganizationKey(for: "deepseek")
        XCTAssertNil(model.lastActionMessage)
    }

    /// A Keychain that cannot be read keeps whatever was shown instead of
    /// clearing the method, like the default method's balance.
    func testAnUnreadableKeychainKeepsTheOrganizationState() async {
        let model = makeModel(secrets: ThrowingSecretStore(), transport: RoutingTransport([:]))
        await model.performRefresh(force: true)
        XCTAssertNil(model.account(id: "openrouter")?.organization)
        // The store accepts the key but cannot read it back: saved, read failed.
        let saved8 = await model.saveOrganizationKey("sk-or-admin", for: "openrouter")
        XCTAssertTrue(saved8)
        XCTAssertNil(model.account(id: "openrouter")?.organization)
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Admin-Schlüssel gespeichert. Abruf fehlgeschlagen.")
    }

    func testAForcedRefreshRunsAfterTheOneAlreadyInFlight() async {
        let transport = GateTransport()
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        model.refresh(force: false)
        await waitUntil { transport.callCount >= 1 }
        XCTAssertEqual(transport.callCount, 1)
        model.refresh(force: true)
        transport.releaseOne()
        await waitUntil { transport.callCount >= 2 }
        transport.releaseOne()
        await waitUntil {
            if case .current = model.account(id: "openrouter")?.quota { return true }
            return false
        }
        XCTAssertEqual(transport.callCount, 2)
    }

    /// Equal state publishes nothing, so a forced refresh reports whether it
    /// found anything newer: the first pass finds the snapshot, a second
    /// pass over the same snapshot says "nothing newer".
    func testForcedRefreshReportsWhetherItFoundNewerData() async {
        let snapshot = ClaudeQuotaSnapshot(
            observedAt: now.addingTimeInterval(-17 * 3_600).timeIntervalSince1970,
            windows: [
                .init(
                    minutes: 300, usedPercent: 30,
                    resetsAt: Int(now.timeIntervalSince1970) + 600)
            ])
        let file = SnapshotBox(nil)
        let clock = SettableClock(now)
        let model = makeModel(
            status: ["claude": (0, #"{"loggedIn":true}"#)], claudeFile: file, clock: clock)
        await signInSeenEarlier(model, clock)
        file.value = snapshot
        XCTAssertNil(model.forcedRefreshOutcome)
        XCTAssertFalse(model.isRefreshing)

        model.refresh(force: true)
        XCTAssertTrue(model.isRefreshing, "busy while the pass runs")
        await waitUntil { model.forcedRefreshOutcome?.sequence == 1 && !model.isRefreshing }
        XCTAssertEqual(
            model.forcedRefreshOutcome,
            .init(sequence: 1, foundNewerData: true))

        model.refresh(force: true)
        await waitUntil { model.forcedRefreshOutcome?.sequence == 2 && !model.isRefreshing }
        XCTAssertEqual(
            model.forcedRefreshOutcome,
            .init(sequence: 2, foundNewerData: false), "same snapshot, nothing newer")
    }

    /// Review finding 2026-10-06 (round 3): an account without a quota (Grok)
    /// only has local facts; a forced pass that changes them found newer
    /// data, one that leaves them equal did not.
    func testForcedRefreshCountsChangedProviderFactsAsNewer() async {
        let source = FactsSource(
            UsageProviderFacts(
                totals: UsageTokenTotals(inputTokens: 10, outputTokens: 2), costUSD: 0.5))
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { $0 == ".grok/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                providerFacts: { $0 == "grok" ? source.facts : nil },
                runLogin: { _, _, _, _ in .exited(0) }))
        await model.performRefresh(force: false)

        model.refresh(force: true)
        await waitUntil { model.forcedRefreshOutcome?.sequence == 1 && !model.isRefreshing }
        XCTAssertEqual(model.forcedRefreshOutcome?.foundNewerData, false, "same facts")

        source.facts = UsageProviderFacts(
            totals: UsageTokenTotals(inputTokens: 40, outputTokens: 9), costUSD: 0.75)
        model.refresh(force: true)
        await waitUntil { model.forcedRefreshOutcome?.sequence == 2 && !model.isRefreshing }
        XCTAssertEqual(model.forcedRefreshOutcome?.foundNewerData, true, "changed facts")
        XCTAssertEqual(model.account(id: "grok")?.providerFacts, source.facts)
    }

    /// A plain refresh (surface opening) shows busy but reports no outcome.
    func testUnforcedRefreshReportsNoOutcome() async {
        let model = makeModel(status: ["claude": (0, #"{"loggedIn":true}"#)])
        model.refresh(force: false)
        XCTAssertTrue(model.isRefreshing)
        await waitUntil { !model.isRefreshing }
        XCTAssertNil(model.forcedRefreshOutcome)
    }

    /// A forced refresh queued behind a running pass still reports its own
    /// outcome, and the busy state lasts until the queue is empty.
    func testQueuedForcedRefreshReportsItsOutcome() async {
        let transport = GateTransport()
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        model.refresh(force: false)
        await waitUntil { transport.callCount >= 1 }
        model.refresh(force: true)
        transport.releaseOne()
        await waitUntil { transport.callCount >= 2 }
        XCTAssertTrue(model.isRefreshing, "still busy with the queued pass")
        XCTAssertNil(model.forcedRefreshOutcome)
        transport.releaseOne()
        await waitUntil { model.forcedRefreshOutcome != nil && !model.isRefreshing }
        XCTAssertEqual(model.forcedRefreshOutcome?.sequence, 1)
    }

    /// Review finding 2026-10-01: quota requests run only while the overview
    /// or the settings are open, so closing the surface drops the queued
    /// follow-up instead of starting another authenticated pass.
    func testClosingTheSurfaceDropsTheQueuedRefresh() async {
        let transport = GateTransport()
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        model.surfaceDidOpen()
        await waitUntil { transport.callCount >= 1 }
        model.refresh(force: true)
        model.surfaceDidClose()
        transport.releaseOne()
        await waitUntil {
            if case .current = model.account(id: "openrouter")?.quota { return true }
            return false
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(transport.callCount, 1, "no follow-up pass after the surface closed")
    }

    /// Review finding 2026-10-01: overview and settings share the model. A
    /// queued refresh survives as long as one of them is still open.
    func testTheQueuedRefreshSurvivesWhileAnotherSurfaceIsOpen() async {
        let transport = GateTransport()
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        model.surfaceDidOpen()
        model.surfaceDidOpen()
        await waitUntil { transport.callCount >= 1 }
        model.refresh(force: true)
        model.surfaceDidClose()
        transport.releaseOne()
        await waitUntil { transport.callCount >= 2 }
        transport.releaseOne()
        XCTAssertEqual(transport.callCount, 2, "the open surface still gets its refresh")
    }

    /// Review finding 2026-10-01: a removal that fails leaves the key, so it
    /// must not invalidate the fetch already in flight.
    func testAFailedRemovalKeepsTheFetchInFlight() async {
        let transport = GateTransport()
        let model = makeModel(secrets: UnremovableSecretStore(), transport: transport)
        model.refresh(force: true)
        await waitUntil { transport.callCount >= 1 }
        model.removeAPIKey(for: "openrouter")
        XCTAssertEqual(model.lastActionMessage, "OpenRouter: Schlüssel konnte nicht entfernt werden.")
        transport.releaseOne()
        await waitUntil {
            if case .current = model.account(id: "openrouter")?.quota { return true }
            return false
        }
    }

    /// Plan F7: both Cursor and Antigravity are now catalog accounts, so
    /// `storedUnsupportedKeys` is empty and locked items read as `.keyInaccessible`
    /// without prompting.
    func testALeftoverKeyOfADroppedAccountIsFoundWithoutAPrompt() async {
        let secrets = RecordingSecretStore(
            ["cursor#key": "sk-cursor-left", "antigravity#key": "sk-agy-left"],
            locked: ["cursor#key", "antigravity#key"])
        let model = makeModel(secrets: secrets)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.storedUnsupportedKeys, [])
        XCTAssertEqual(model.account(id: "antigravity")?.key, .inaccessible)
        XCTAssertEqual(model.account(id: "cursor")?.key, .inaccessible)
        XCTAssertFalse(
            secrets.reads.contains { $0.policy == .interactive }, "the pass never prompts")
        XCTAssertEqual(secrets.writes, [], "finding a key never removes it")
    }

    /// Plan F7: `removeUnsupportedKey` never deletes a supported catalog
    /// account's key.
    func testRemovingALeftoverKeyDeletesOnlyThatItem() async {
        let secrets = RecordingSecretStore(["cursor": "sk-cursor-left", "deepseek": "sk-ds"])
        let model = makeModel(secrets: secrets)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.storedUnsupportedKeys, [])

        model.removeUnsupportedKey(for: "deepseek")
        model.removeUnsupportedKey(for: "cursor")
        XCTAssertEqual(secrets.writes, [], "supported accounts are not removed via unsupported action")
        XCTAssertEqual(secrets.stored("deepseek"), "sk-ds")
        XCTAssertEqual(secrets.stored("cursor"), "sk-cursor-left")
    }

    /// Gemini's key is stored under the account id, its row carries the
    /// client id `gemini-cli`; only the account id removes it.
    func testALeftoverGeminiKeyStaysUntilTheUserRemovesIt() async {
        let secrets = RecordingSecretStore(["gemini": "g-left"])
        let model = makeModel(secrets: secrets)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.storedUnsupportedKeys, ["gemini"])
        XCTAssertEqual(secrets.stored("gemini"), "g-left")
        model.removeUnsupportedKey(for: "gemini")
        XCTAssertNil(secrets.stored("gemini"))
        XCTAssertEqual(model.lastActionMessage, "Gemini CLI: Gespeicherter Schlüssel entfernt.")
    }

    /// Plan F7: when no unsupported account exists, `removeUnsupportedKey` is a
    /// safe no-op even on an unremovable store.
    func testAFailedLeftoverKeyRemovalKeepsTheKeyListed() async {
        let model = makeModel(secrets: UnremovableSecretStore())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.storedUnsupportedKeys, [])
        model.removeUnsupportedKey(for: "cursor")
        XCTAssertEqual(model.storedUnsupportedKeys, [])
        XCTAssertNil(model.lastActionMessage)
    }

    /// PR review 2026-10-01: a failed balance request must not arm the
    /// throttle; the next non-forced refresh asks the provider again.
    func testAFailedBalanceFetchIsRetriedOnTheNextRefresh() async {
        let transport = FixedTransport()
        transport.status = 500
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        await model.performRefresh(force: false)
        XCTAssertEqual(model.account(id: "openrouter")?.quota, .failed)
        XCTAssertEqual(transport.calls, 1)
        transport.status = 200
        await model.performRefresh(force: false)
        XCTAssertEqual(transport.calls, 2, "a failure is not throttled like a value")
        if case .current = model.account(id: "openrouter")?.quota {
        } else {
            XCTFail("the retry delivers the value")
        }
    }

    func testRejectedKeyOnSaveSaysTheProviderRejectedIt() async {
        let transport = FixedTransport()
        transport.status = 401
        let model = makeModel(transport: transport)
        let saved = await model.saveAPIKey("sk-bad", for: "deepseek")
        XCTAssertTrue(saved)
        XCTAssertEqual(model.account(id: "deepseek")?.quota, .unauthorized)
        XCTAssertEqual(model.lastActionMessage, "DeepSeek: Schlüssel gespeichert, vom Anbieter abgelehnt.")
    }

    func testARemovedKeyIsNotRevivedByTheFetchAlreadyInFlight() async {
        let transport = GateTransport()
        let model = makeModel(
            secrets: InMemorySecretStore(["openrouter": "sk-or-test"]), transport: transport)
        model.refresh(force: true)
        await waitUntil { transport.callCount >= 1 }
        model.removeAPIKey(for: "openrouter")
        transport.releaseOne()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .signedOut)
        XCTAssertEqual(model.account(id: "openrouter")?.quota, .notConnected)
    }

    /// A keychain read that throws is a completed, failed check (review
    /// 2026-10-01): never "signed out", and never an endless pending check.
    func testAKeychainFailureIsAFailedCheckInsteadOfSignedOut() async {
        let model = makeModel(secrets: ThrowingSecretStore())
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .checkFailed)
        XCTAssertEqual(model.account(id: "qwen")?.signIn, .checkFailed)
        XCTAssertEqual(model.account(id: "openrouter")?.quota, .notConnected)
    }

    func testUnavailableBalanceIsNotShownAsCurrent() async {
        let transport = FixedTransport()
        transport.body = #"{"is_available":false,"balance_infos":[{"currency":"USD","total_balance":"9.00"}]}"#
        let model = makeModel(
            secrets: InMemorySecretStore(["deepseek": "sk-x"]), transport: transport)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "deepseek")?.quota, .unavailable)
    }

    func testRejectedKeyShowsUnauthorizedNotAValue() async {
        let transport = FixedTransport()
        transport.status = 401
        let model = makeModel(secrets: InMemorySecretStore(["deepseek": "sk-bad"]), transport: transport)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "deepseek")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "deepseek")?.quota, .unauthorized)
    }

    func testInvalidKeysAreRefused() async {
        let model = makeModel()
        let invalid = await model.saveAPIKey("two words", for: "openrouter")
        XCTAssertFalse(invalid)
        XCTAssertEqual(model.account(id: "openrouter")?.signIn, .unknown)
    }

    // MARK: Two methods per account (ADR-021 amendment 2026-10-09, A1)

    /// The combined row state and `isVerified` over every pairing of the
    /// two methods. A stored key alone is never verified; a rejected key
    /// next to a signed-in client leaves the sign-in verified.
    func testTheTwoMethodsCombineIntoOneRowStateAndOnlyEvidenceVerifies() {
        let codex = UsageAccountCatalog.descriptor(id: "codex")!
        let openrouter = UsageAccountCatalog.descriptor(id: "openrouter")!
        let reading = AccountQuotaReading.creditLimit(
            limit: nil, remaining: 1, used: nil, currency: "USD", resetPeriod: nil)
        func account(
            _ descriptor: UsageAccountDescriptor, _ cli: AccountSignInState,
            _ key: AccountKeyState, _ quota: AccountQuotaState
        ) -> AccountsModel.Account {
            .init(descriptor: descriptor, cliSignIn: cli, key: key, quota: quota)
        }
        // none
        let none = account(codex, .signedOut, .none, .notConnected)
        XCTAssertEqual(none.signIn, .signedOut)
        XCTAssertFalse(none.isVerified)
        // sign-in only
        let signInOnly = account(codex, .signedIn(plan: "ChatGPT"), .none, .noRecentValue)
        XCTAssertEqual(signInOnly.signIn, .signedIn(plan: "ChatGPT"))
        XCTAssertTrue(signInOnly.isSignInVerified)
        XCTAssertFalse(signInOnly.isKeyVerified)
        XCTAssertTrue(signInOnly.isVerified)
        // key only, stored (codex: handed to the client, never verifiable)
        let keyOnly = account(codex, .signedOut, .stored, .notConnected)
        XCTAssertEqual(keyOnly.signIn, .keyStored)
        XCTAssertFalse(keyOnly.isVerified, "a stored key is not evidence")
        // key only, verified by the balance endpoint
        let keyVerified = account(openrouter, .signedOut, .stored, .current(reading, observedAt: now))
        XCTAssertEqual(keyVerified.signIn, .keyStored)
        XCTAssertTrue(keyVerified.isKeyVerified)
        XCTAssertTrue(keyVerified.isVerified)
        // both
        let both = account(codex, .signedIn(plan: nil), .stored, .noRecentValue)
        XCTAssertEqual(both.signIn, .signedIn(plan: nil), "the connected sign-in leads the row")
        XCTAssertTrue(both.isVerified)
        // both, key rejected
        let rejected = account(openrouter, .signedIn(plan: nil), .stored, .unauthorized)
        XCTAssertEqual(rejected.signIn, .signedIn(plan: nil))
        XCTAssertFalse(rejected.isKeyVerified)
        XCTAssertTrue(rejected.isSignInVerified)
        // both, key unreadable
        let unreadable = account(codex, .signedIn(plan: nil), .inaccessible, .noRecentValue)
        XCTAssertEqual(unreadable.signIn, .signedIn(plan: nil))
        XCTAssertTrue(unreadable.isVerified)
        let unreadableAlone = account(codex, .signedOut, .inaccessible, .notConnected)
        XCTAssertEqual(unreadableAlone.signIn, .keyInaccessible)
        XCTAssertFalse(unreadableAlone.isVerified)
        let failedAlone = account(codex, .signedOut, .readFailed, .notConnected)
        XCTAssertEqual(failedAlone.signIn, .checkFailed)
        // the legacy one-state initializer splits the same way
        let legacy = AccountsModel.Account(descriptor: codex, signIn: .keyStored, quota: .notConnected)
        XCTAssertEqual(legacy.cliSignIn, .signedOut)
        XCTAssertEqual(legacy.key, .stored)
    }

    /// Accounts with a sign-in check keep their key in `<id>#key`; key-only
    /// accounts keep the bare item every existing installation has.
    func testKeysOfSignInAccountsLiveInTheirOwnItemAndKeyOnlyAccountsKeepTheBareOne() async {
        let secrets = RecordingSecretStore([:])
        let model = makeModel(secrets: secrets, transport: openRouterTransport())
        for (id, key) in [
            ("claude", "sk-ant-test"), ("codex", "sk-oai-test"),
            ("openrouter", "sk-or-test"), ("deepseek", "sk-ds-test"),
        ] {
            let saved = await model.saveAPIKey(key, for: id)
            XCTAssertTrue(saved, id)
        }
        XCTAssertEqual(secrets.stored("claude#key"), "sk-ant-test")
        XCTAssertEqual(secrets.stored("codex#key"), "sk-oai-test")
        XCTAssertNil(secrets.stored("claude"), "the bare item stays free for nothing else")
        XCTAssertEqual(secrets.stored("openrouter"), "sk-or-test")
        XCTAssertEqual(secrets.stored("deepseek"), "sk-ds-test")
        XCTAssertNil(secrets.stored("openrouter#key"))
        XCTAssertEqual(model.account(id: "claude")?.key, .stored)
        XCTAssertEqual(model.account(id: "codex")?.key, .stored)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .keyStored)
        XCTAssertFalse(model.account(id: "claude")!.isVerified, "storedOnly never verifies")
        model.removeAPIKey(for: "codex")
        XCTAssertNil(secrets.stored("codex#key"))
        XCTAssertEqual(model.account(id: "codex")?.key, AccountKeyState.none)
    }

    /// An existing installation: bare items and `#admin` items read exactly
    /// as before, and a CLI account's bare item is not mistaken for its key.
    func testExistingItemsReadUnchangedAndAClaudeBareItemIsNotAKey() async {
        let secrets = RecordingSecretStore([
            "openrouter": "sk-or-old", "deepseek": "sk-ds-old", "claude#admin": "sk-ant-admin",
            "claude": "sk-stray", "codex#key": "sk-oai-key",
        ])
        let model = makeModel(
            secrets: secrets, transport: openRouterTransport(),
            status: ["codex": (1, "Not logged in")])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "openrouter")?.key, .stored)
        XCTAssertEqual(model.account(id: "deepseek")?.key, .stored)
        XCTAssertEqual(model.account(id: "codex")?.key, .stored)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "claude")?.key, AccountKeyState.none)
        XCTAssertTrue(secrets.reads.contains { $0.item == "claude#admin" })
        XCTAssertFalse(secrets.reads.contains { $0.item == "claude" }, "never the bare claude item")
        XCTAssertTrue(secrets.reads.contains { $0.item == "openrouter" })
        XCTAssertFalse(secrets.reads.contains { $0.item == "openrouter#key" })
        XCTAssertEqual(
            AccountsModel.storedKeyProviderIDs(model.accounts), ["codex", "deepseek"],
            "OpenRouter has no client, so no hover row")
    }

    /// The stored Codex key reaches `codex login --with-api-key` on stdin
    /// only, with the user's confirmation; afterwards Codex's own status
    /// names the result.
    func testTheCodexKeyIsHandedToTheClientOnStdinOnly() async {
        let secrets = RecordingSecretStore(["codex#key": "sk-oai-handover"])
        let model = makeModel(
            secrets: secrets, status: ["codex": (1, "Not logged in")],
            statusAfterHandOver: ["codex": (0, "Logged in using an API key")])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .keyStored)
        XCTAssertTrue(model.canHandKeyToClient("codex"))
        XCTAssertFalse(model.canHandKeyToClient("claude"), "Claude documents no hand-over")

        var markedDuringHandOver = false
        var secondStartRan = true
        whileHandingOver = {
            // Its own marker, not the browser login's: no dead cancel, no
            // "im Browser" text, and nothing else may start meanwhile.
            markedDuringHandOver =
                model.handingOverKey.contains("codex")
                && !model.signingIn.contains("codex")
            model.startCLISignIn("codex")
            secondStartRan = model.signingIn.contains("codex")
        }
        let ran = await model.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        XCTAssertTrue(ran)
        XCTAssertTrue(markedDuringHandOver)
        XCTAssertFalse(secondStartRan, "a login cannot start during the hand-over")
        XCTAssertTrue(model.handingOverKey.isEmpty)
        XCTAssertEqual(handOvers.count, 1)
        XCTAssertEqual(handOvers.first?.path, "/bin/codex")
        XCTAssertEqual(handOvers.first?.arguments, ["login", "--with-api-key"])
        XCTAssertEqual(handOvers.first?.payload, Data("sk-oai-handover\n".utf8))
        XCTAssertFalse(handOvers.first!.arguments.joined().contains("sk-oai"), "never an argument")
        XCTAssertEqual(logins.count, 0, "not the browser login path")
        XCTAssertEqual(model.account(id: "codex")?.signIn, .signedIn(plan: "API-Schlüssel"))
        XCTAssertEqual(model.account(id: "codex")?.key, .stored, "the key stays stored")
        XCTAssertTrue(model.account(id: "codex")!.isSignInVerified)
        XCTAssertTrue(
            secrets.reads.filter { $0.item == "codex#key" }
                .allSatisfy { $0.policy == .noninteractive })
        XCTAssertEqual(model.actionMessage(for: "codex"), "Codex: Schlüssel übergeben, angemeldet.")
    }

    /// A balance request carries the key only for the source its capability
    /// names: every catalog row with a network source declares `verifiedBy`
    /// it, and a `storedOnly` or mismatched row would send nothing.
    func testTheKeyIsSentOnlyToTheSourceItIsVerifiedBy() {
        let networkSources: [UsageAccountQuotaSource] = [.openRouterKey, .deepSeekBalance, .moonshotBalance]
        for descriptor in UsageAccountCatalog.all where networkSources.contains(descriptor.quotaSource) {
            XCTAssertTrue(AccountsModel.sendsKeyToQuotaSource(descriptor), descriptor.id)
        }
        func row(_ key: UsageAccountKeyCapability) -> UsageAccountDescriptor {
            UsageAccountDescriptor(
                id: "probe", displayName: "Probe", group: .provider, clientProviderID: nil,
                signInCapability: .apiKeyPage(URL(string: "https://platform.deepseek.com/api_keys")!, .keyPage),
                keyCapability: key,
                quotaSource: .deepSeekBalance)
        }
        XCTAssertFalse(AccountsModel.sendsKeyToQuotaSource(row(.storedOnly)))
        XCTAssertFalse(
            AccountsModel.sendsKeyToQuotaSource(
                row(.handedToClient(command: "probe", arguments: []))))
        XCTAssertFalse(AccountsModel.sendsKeyToQuotaSource(row(.verifiedBy(.moonshotBalance))))
        XCTAssertTrue(AccountsModel.sendsKeyToQuotaSource(row(.verifiedBy(.deepSeekBalance))))
    }

    /// Nothing runs without a stored key or without the program, and an
    /// inaccessible key is named rather than prompted for.
    func testTheHandOverRefusesWithoutAKeyOrAProgram() async {
        let noKey = makeModel(secrets: RecordingSecretStore([:]))
        await noKey.performRefresh(force: true)
        XCTAssertFalse(noKey.canHandKeyToClient("codex"))
        let ranWithoutKey = await noKey.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        XCTAssertFalse(ranWithoutKey)
        XCTAssertEqual(handOvers.count, 0)
        XCTAssertEqual(noKey.actionMessage(for: "codex"), "Codex: Kein Schlüssel gespeichert.")

        let locked = RecordingSecretStore(["codex#key": "sk-oai"], locked: ["codex#key"])
        let inaccessible = makeModel(secrets: locked)
        await inaccessible.performRefresh(force: true)
        XCTAssertEqual(inaccessible.account(id: "codex")?.key, .inaccessible)
        XCTAssertFalse(inaccessible.canHandKeyToClient("codex"))
        let ranInaccessible = await inaccessible.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        XCTAssertFalse(ranInaccessible)
        XCTAssertEqual(handOvers.count, 0)
        XCTAssertTrue(locked.reads.allSatisfy { $0.policy == .noninteractive })

        let noProgram = makeModel(secrets: RecordingSecretStore(["codex#key": "sk-oai"]), executables: [])
        await noProgram.performRefresh(force: true)
        XCTAssertFalse(noProgram.canHandKeyToClient("codex"))
        let ranWithoutProgram = await noProgram.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        XCTAssertFalse(ranWithoutProgram)
        XCTAssertEqual(handOvers.count, 0)
    }

    /// A rejected hand-over leaves the key stored and the sign-in as the
    /// client reports it.
    func testARejectedHandOverKeepsTheKeyAndNamesTheOutcome() async {
        let model = makeModel(
            secrets: RecordingSecretStore(["codex#key": "sk-oai"]),
            status: ["codex": (1, "Not logged in")], handOverOutcome: .exited(1))
        await model.performRefresh(force: true)
        let ran = await model.handKeyToClient("codex", confirmation: .userConfirmedReplacingClientSignIn)
        XCTAssertTrue(ran)
        XCTAssertEqual(model.account(id: "codex")?.key, .stored)
        XCTAssertEqual(model.account(id: "codex")?.signIn, .keyStored)
        XCTAssertEqual(model.actionMessage(for: "codex"), "Codex: Das Programm hat den Schlüssel nicht angenommen.")
    }

    /// Claude's Console variant runs `claude auth login --console`; every
    /// other account has no such variant.
    func testTheClaudeConsoleSignInRunsTheDocumentedVariant() async throws {
        let model = makeModel(status: ["claude": (1, "{\"loggedIn\":false}")])
        model.startCLISignIn("claude", console: true)
        await waitUntil { self.logins.count == 1 }
        XCTAssertEqual(logins.first?.path, "/bin/claude")
        XCTAssertEqual(logins.first?.arguments, ["auth", "login", "--console"])
        model.startCLISignIn("codex", console: true)
        XCTAssertEqual(logins.count, 1, "Codex has no Console variant")
    }

    /// A stored key next to a signed-out Claude is not a sign-in: the
    /// snapshot quota stays off and the row reads the key only.
    func testAStoredClaudeKeyNextToASignedOutClientIsNotConnected() async {
        let model = makeModel(
            secrets: RecordingSecretStore(["claude#key": "sk-ant"]),
            status: ["claude": (1, "{\"loggedIn\":false}")],
            claude: ClaudeQuotaSnapshot(observedAt: now.timeIntervalSince1970, windows: []))
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "claude")?.cliSignIn, .signedOut)
        XCTAssertEqual(model.account(id: "claude")?.key, .stored)
        XCTAssertEqual(model.account(id: "claude")?.signIn, .keyStored)
        XCTAssertEqual(model.account(id: "claude")?.quota, .notConnected)
        XCTAssertFalse(model.account(id: "claude")!.isVerified)
    }

    /// The provider's own login runs in the background (no Terminal), then
    /// the account is checked again and the result named.
    /// The browser page must end up in front: AISM steps back BEFORE the CLI
    /// that opens the browser starts, and does nothing to come back.
    func testBrowserSignInYieldsTheForegroundBeforeTheCLIStarts() async throws {
        let events = SignInEventLog()
        let model = makeModel(events: events)
        model.startCLISignIn("grok")
        for _ in 0..<200 where model.signingIn.contains("grok") {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(
            events.entries, ["hide", "yield", "runLogin", "restore"],
            "hide and step back before the CLI starts, restore when it ends")
    }

    func testSettingsAreRestoredWhenTheLoginFailsOrIsCancelled() async throws {
        for outcome in [CLILoginRunner.Outcome.exited(1), .cancelled, .timedOut, .launchFailed] {
            let events = SignInEventLog()
            let model = makeModel(events: events, loginOutcome: outcome)
            model.startCLISignIn("grok")
            for _ in 0..<200 where model.signingIn.contains("grok") {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(events.entries, ["hide", "yield", "runLogin", "restore"], "\(outcome)")
        }
    }

    func testMissingClientNeverYieldsAndKeyAccountsHaveNoBrowserSignIn() {
        let events = SignInEventLog()
        let model = makeModel(executables: [], events: events)
        model.startCLISignIn("grok")
        model.startCLISignIn("openrouter")
        XCTAssertEqual(events.entries, [])
    }

    /// A link has no end event: the window stays hidden until the user
    /// reopens the settings.
    func testOpeningAKeyPageLinkHidesAndYieldsWithoutRestoring() {
        let events = SignInEventLog()
        makeModel(events: events).willOpenBrowserLink()
        XCTAssertEqual(events.entries, ["hide", "yield"])
    }

    func testSettingsVisibilityHandoffRestoresOnlyWhatItHid() {
        var handoff = SettingsVisibilityHandoff()
        XCTAssertFalse(handoff.hide(isVisible: false), "a window that was not showing is not hidden")
        XCTAssertFalse(handoff.restore(), "and so is not restored")

        XCTAssertTrue(handoff.hide(isVisible: true))
        XCTAssertTrue(handoff.restore())
        XCTAssertFalse(handoff.restore(), "restoring twice does nothing")

        // The user reopened or closed the settings meanwhile.
        XCTAssertTrue(handoff.hide(isVisible: true))
        handoff.userChoseVisibility()
        XCTAssertFalse(handoff.restore(), "never restored over the user's choice")
    }

    /// A background login opens the browser and needs the full hand-off; a
    /// key page opens the browser too but the settings stay for the paste,
    /// a Terminal login brings its own window, and the PKCE flow opens its
    /// page from the sheet.
    func testTheFocusPolicyYieldsOnlyForBrowserSignIns() {
        let background = UsageAccountSignInCapability.backgroundCLI(
            command: "grok", arguments: ["login"],
            check: .credentialFilePresent(relativePath: ".grok/auth.json"))
        XCTAssertTrue(SignInFocusPolicy.yieldsActivation(for: background))
        XCTAssertTrue(SignInFocusPolicy.hidesSettings(for: background))
        let terminal = UsageAccountSignInCapability.terminalCLI(
            command: "qwen", instruction: "/auth", check: nil)
        XCTAssertFalse(SignInFocusPolicy.yieldsActivation(for: terminal))
        XCTAssertFalse(SignInFocusPolicy.hidesSettings(for: terminal))
        let keyPage = UsageAccountSignInCapability.apiKeyPage(
            URL(string: "https://docs.z.ai/devpack/quick-start")!, .guide)
        XCTAssertTrue(SignInFocusPolicy.yieldsActivation(for: keyPage))
        XCTAssertFalse(SignInFocusPolicy.hidesSettings(for: keyPage), "the key is pasted into the sheet")
        XCTAssertFalse(SignInFocusPolicy.yieldsActivation(for: .oauthPKCE))
        XCTAssertFalse(SignInFocusPolicy.hidesSettings(for: .oauthPKCE))
        for descriptor in UsageAccountCatalog.all {
            XCTAssertEqual(
                SignInFocusPolicy.hidesSettings(for: descriptor.signInCapability),
                descriptor.signInCapability.runsInBackground, descriptor.id)
        }
        XCTAssertTrue(SignInFocusPolicy.restoresSettingsWhenSignInEnds)
        XCTAssertFalse(SignInFocusPolicy.activatesWhenSignInFinishes)
    }

    /// A Terminal login (ADR-021 A1) opens the client in a visible Terminal
    /// and nothing else: the closure gets the executable path alone, never
    /// a key or an argument, no browser hand-off runs, and the sheet is told
    /// what to type there.
    func testATerminalSignInOpensTheClientAloneInTerminal() async {
        let events = SignInEventLog()
        let model = makeModel(
            secrets: RecordingSecretStore(["qwen": "sk-qwen-stored", "kimi": "sk-kimi-stored"]),
            executables: ["qwen", "kimi", "vibe"], events: events)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "qwen")?.cliSignIn, .notCheckable)
        XCTAssertTrue(model.canSignIn("qwen"), "the program is there")

        let openedQwenModel = await model.startTerminalSignIn("qwen")

        XCTAssertTrue(openedQwenModel)
        XCTAssertEqual(terminals, ["/bin/qwen"])
        XCTAssertEqual(events.entries, ["openTerminal"], "no hide, no yield: Terminal brings its own window")
        XCTAssertEqual(logins.count, 0, "nothing runs in the background")
        XCTAssertEqual(
            model.actionMessage(for: "qwen"),
            "Qwen: Im Terminal läuft „qwen“. Dort anmelden: /auth")
        XCTAssertFalse(model.actionMessage(for: "qwen")!.contains("sk-qwen"), "no key in the message")
        XCTAssertTrue(model.signingIn.isEmpty, "a Terminal login has no end event AISM could wait for")
        XCTAssertEqual(
            model.account(id: "qwen")?.cliSignIn, .notCheckable,
            "opening the Terminal proves no sign-in")

        let openedMistralModel = await model.startTerminalSignIn("mistral")

        XCTAssertTrue(openedMistralModel)
        XCTAssertEqual(terminals, ["/bin/qwen", "/bin/vibe"], "the executable name, not the instruction")
        XCTAssertEqual(terminalCommands, ["qwen", "vibe"])
        XCTAssertEqual(
            terminalRunsProgram, [true, false],
            "qwen's TUI runs; `vibe --setup` is a command line Terminal cannot be handed, so only the window opens")
        XCTAssertEqual(
            model.actionMessage(for: "mistral"),
            "Mistral: Terminal ist offen. Dort eingeben: vibe --setup")
    }

    /// Muse's Terminal login passes the catalog command so the launch
    /// environment can set `MUSE_NO_AUTO_UPDATE`. Its login is the command
    /// line `muse login`, which `open` cannot pass to Terminal: the window
    /// opens without the program and the sheet shows the command to type,
    /// instead of the old bare `muse` start.
    func testAMuseTerminalSignInOpensTheWindowForTheTypedCommand() async {
        let model = makeModel(executables: ["muse"])
        await model.performRefresh(force: true)
        let opened = await model.startTerminalSignIn("muse")
        XCTAssertTrue(opened)
        XCTAssertEqual(terminals, ["/bin/muse"])
        XCTAssertEqual(terminalCommands, ["muse"])
        XCTAssertEqual(terminalRunsProgram, [false])
        XCTAssertEqual(
            model.actionMessage(for: "muse"),
            "Meta Muse: Terminal ist offen. Dort eingeben: muse login")
        XCTAssertEqual(
            AccountsModel.terminalSignInMessage(name: "Qwen", command: "qwen", instruction: "/auth"),
            "Qwen: Im Terminal läuft „qwen“. Dort anmelden: /auth")
    }

    /// The Terminal path refuses what it cannot do and names why: a missing
    /// program, an account whose login runs in the background or that
    /// documents none, a Terminal that did not open.
    func testATerminalSignInRefusesTheWrongAccountsAndNamesAMissingProgram() async {
        let model = makeModel(executables: ["claude"])
        await model.performRefresh(force: true)
        XCTAssertFalse(model.canSignIn("kilo"), "its program is missing")
        let openedKiloModel = await model.startTerminalSignIn("kilo")
        XCTAssertFalse(openedKiloModel)
        XCTAssertEqual(model.actionMessage(for: "kilo"), "Kilo Code: Programm „kilo“ nicht gefunden.")
        let openedClaudeModel = await model.startTerminalSignIn("claude")
        XCTAssertFalse(openedClaudeModel, "a background login never opens Terminal")
        let openedDeepseekModel = await model.startTerminalSignIn("deepseek")
        XCTAssertFalse(openedDeepseekModel, "no documented sign-in")
        let openedOpenrouterModel = await model.startTerminalSignIn("openrouter")
        XCTAssertFalse(openedOpenrouterModel)
        XCTAssertEqual(terminals, [])
        XCTAssertNil(model.actionMessage(for: "claude"))

        let closed = makeModel(executables: ["qwen"], terminalOpens: false)
        await closed.performRefresh(force: true)
        let openedQwenClosed = await closed.startTerminalSignIn("qwen")
        XCTAssertFalse(openedQwenClosed)
        XCTAssertEqual(terminals, ["/bin/qwen"])
        XCTAssertEqual(closed.actionMessage(for: "qwen"), "Qwen: Terminal konnte nicht geöffnet werden.")
    }

    func testCLISignInRunsTheProvidersOwnLoginInTheBackground() async throws {
        let model = makeModel(status: ["claude": (0, #"{"loggedIn":true,"subscriptionType":"pro"}"#)])
        model.startCLISignIn("claude")
        XCTAssertTrue(model.signingIn.contains("claude"))
        let deadline = Date().addingTimeInterval(5)
        while model.signingIn.contains("claude"), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(logins.first?.path, "/bin/claude")
        XCTAssertEqual(logins.first?.arguments, ["auth", "login"])
        XCTAssertEqual(loginCommands, ["claude"])
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedIn(plan: "Pro"))
        XCTAssertEqual(model.lastActionMessage, "Claude: angemeldet.")

        model.startCLISignIn("kilo")
        XCTAssertEqual(logins.count, 1, "a terminal sign-in starts nothing in the background")
        XCTAssertFalse(model.canSignIn("kilo"), "its program is missing; the key route is separate")
        model.startCLISignIn("mimo")
        XCTAssertEqual(logins.count, 1, "a missing CLI starts nothing")
        XCTAssertFalse(model.canSignIn("mimo"))
        XCTAssertFalse(model.canSignIn("openrouter"), "no documented sign-in; the key is its own method")
    }

    // MARK: Abmelden (task C). No test runs a real CLI: logout is injected.

    private func signOut(_ model: AccountsModel, _ id: String) async throws {
        model.startCLISignOut(id)
        for _ in 0..<300 where model.signingOut.contains(id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    func testSignOutOfAFileAccountNeedsExitZeroAndTheFileGone() async throws {
        let model = makeModel(files: [".grok/auth.json"], filesAfterLogout: [])
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "grok")?.signIn, .credentialFound)
        XCTAssertTrue(model.canSignOut("grok"))
        try await signOut(model, "grok")
        XCTAssertEqual(logouts.map(\.arguments), [["logout"]])
        XCTAssertEqual(logouts.map(\.command), ["grok"])
        XCTAssertEqual(model.account(id: "grok")?.signIn, .signedOut)
        XCTAssertEqual(model.account(id: "grok")?.quota, .notConnected)
        XCTAssertNil(model.account(id: "grok")?.providerFacts)
        XCTAssertEqual(model.actionMessage(for: "grok"), "Grok: abgemeldet.")
        let content = UsageOverviewPresenter.content(
            accounts: model.accounts.map {
                ($0.descriptor, $0.signIn, $0.quota)
            })
        XCTAssertFalse(
            content.cards.contains { $0.id == "grok" },
            "the card goes away without reopening the overview")
    }

    func testExitZeroWithTheFileStillThereNeverClaimsLoggedOut() async throws {
        let model = makeModel(files: [".grok/auth.json"])
        await model.performRefresh(force: true)
        try await signOut(model, "grok")
        XCTAssertEqual(model.account(id: "grok")?.signIn, .credentialFound)
        XCTAssertEqual(
            model.actionMessage(for: "grok"),
            "Grok: Abmelden beendet, die Anmeldedatei ist noch vorhanden (lokal erkannt).")
    }

    func testFailingLogoutSaysWhatIsLeft() async throws {
        let stays = makeModel(files: [".grok/auth.json"], logoutOutcome: .exited(1))
        await stays.performRefresh(force: true)
        try await signOut(stays, "grok")
        XCTAssertEqual(
            stays.actionMessage(for: "grok"),
            "Grok: Abmelden fehlgeschlagen. Die Anmeldung besteht weiterhin.")
        let gone = makeModel(
            files: [".grok/auth.json"], logoutOutcome: .exited(1),
            filesAfterLogout: [])
        await gone.performRefresh(force: true)
        try await signOut(gone, "grok")
        XCTAssertEqual(
            gone.actionMessage(for: "grok"),
            "Grok: Abmelden meldete einen Fehler, die Anmeldung ist aber weg.")
    }

    func testSignOutOfAStatusAccountChecksTheStatusCommandAfterwards() async throws {
        let signedIn = (Int32(0), #"{"loggedIn":true,"subscriptionType":"max"}"#)
        let signedOut = (Int32(1), #"{"loggedIn":false}"#)
        let model = makeModel(
            status: ["claude": signedIn],
            statusAfterLogout: ["claude": signedOut])
        await model.performRefresh(force: true)
        XCTAssertTrue(model.canSignOut("claude"))
        try await signOut(model, "claude")
        XCTAssertEqual(logouts.map(\.arguments), [["auth", "logout"]])
        XCTAssertEqual(logouts.map(\.command), ["claude"])
        XCTAssertEqual(model.account(id: "claude")?.signIn, .signedOut)
        XCTAssertEqual(model.actionMessage(for: "claude"), "Claude: abgemeldet.")

        let still = makeModel(status: ["claude": signedIn], logoutOutcome: .exited(0))
        await still.performRefresh(force: true)
        try await signOut(still, "claude")
        XCTAssertEqual(
            still.actionMessage(for: "claude"),
            "Claude: Abmelden beendet, der Anbieter meldet weiterhin eine Anmeldung.")
        XCTAssertNotEqual(still.actionMessage(for: "claude"), "Claude: abgemeldet.")
    }

    func testSignOutMessagesForTimeoutLaunchFailureAndUnknownStatus() {
        typealias Model = AccountsModel
        XCTAssertEqual(
            Model.signOutMessage(name: "Codex", outcome: .timedOut, proof: .gone, source: .providerStatus),
            "Codex: Abmelden nach 20 Sekunden beendet. Status nicht bestätigt.")
        XCTAssertEqual(
            Model.signOutMessage(
                name: "Codex", outcome: .launchFailed, proof: .unknown,
                source: .providerStatus),
            "Codex: Abmelden konnte nicht gestartet werden.")
        XCTAssertEqual(
            Model.signOutMessage(
                name: "Codex", outcome: .exited(0), proof: .unknown,
                source: .providerStatus),
            "Codex: Abmelden beendet, Status nicht ermittelbar.")
        XCTAssertEqual(
            Model.signOutMessage(
                name: "Codex", outcome: .exited(2), proof: .unknown,
                source: .providerStatus),
            "Codex: Abmelden fehlgeschlagen. Status nicht ermittelbar.")
        XCTAssertEqual(
            Model.signOutMessage(
                name: "Codex", outcome: .cancelled, proof: .remains,
                source: .providerStatus),
            "Codex: Abmelden abgebrochen.")
    }

    func testCanSignOutOnlyWhenDocumentedConnectedInstalledAndIdle() async throws {
        let model = makeModel(
            executables: ["claude", "codex", "grok", "mimo", "kilo"],
            status: [
                "claude": (0, #"{"loggedIn":true}"#),
                "codex": (1, "Not logged in"),
            ],
            files: [
                ".grok/auth.json", ".local/share/mimocode/auth.json",
                ".local/share/kilo/auth.json",
            ])
        await model.performRefresh(force: true)
        XCTAssertTrue(model.canSignOut("claude"))
        XCTAssertFalse(model.canSignOut("codex"), "not signed in")
        XCTAssertTrue(model.canSignOut("grok"))
        XCTAssertFalse(model.canSignOut("mimo"), "MiMo's logout has no --provider: a picker")
        XCTAssertFalse(model.canSignOut("kilo"), "no documented logout")
        XCTAssertFalse(model.canSignOut("openrouter"), "API keys have Entfernen")
        let muse = makeModel(executables: ["muse"], files: [".config/muse/auth.json"])
        await muse.performRefresh(force: true)
        XCTAssertTrue(muse.canSignOut("muse"))
        try await signOut(muse, "muse")
        XCTAssertEqual(logouts.map(\.command), ["muse"])
        XCTAssertEqual(logouts.map(\.arguments), [["logout"]])
        XCTAssertEqual(logouts.map(\.path), ["/bin/muse"])
        let missing = makeModel(executables: [], files: [".grok/auth.json"])
        await missing.performRefresh(force: true)
        XCTAssertFalse(missing.canSignOut("grok"), "program not installed")
    }

    func testSignInAndSignOutNeverOverlap() async throws {
        let model = makeModel(files: [".grok/auth.json"])
        await model.performRefresh(force: true)
        model.startCLISignOut("grok")
        XCTAssertTrue(model.signingOut.contains("grok"))
        XCTAssertFalse(model.canSignOut("grok"), "a second logout while one runs")
        model.startCLISignIn("grok")
        XCTAssertFalse(model.signingIn.contains("grok"), "no sign-in while a logout runs")
        for _ in 0..<300 where model.signingOut.contains("grok") {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(logins.count, 0)
        XCTAssertEqual(logouts.count, 1)
    }

    // MARK: Honest sign-in result (task B, RC1 and facts)

    private func signIn(_ model: AccountsModel, _ id: String) async throws {
        model.startCLISignIn(id)
        for _ in 0..<300 where model.signingIn.contains(id) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // The follow-up check and quota read run after `signingIn` clears.
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    /// T1: a stale credential file is not evidence of a login. A failed login
    /// that leaves the old file must never read as success.
    func testFailedLoginWithAStaleCredentialFileNeverClaimsSuccess() async throws {
        let model = makeModel(files: [".grok/auth.json"], loginOutcome: .exited(1))
        try await signIn(model, "grok")
        XCTAssertNotEqual(model.lastActionMessage, "Grok: angemeldet.")
        XCTAssertEqual(model.lastActionMessage?.contains("fehlgeschlagen (Exit-Code 1)"), true)
    }

    /// T9: the post-login path recomputes the provider facts of the account.
    func testPostLoginRecomputesProviderFacts() async throws {
        let facts = UsageProviderFacts(
            totals: UsageTokenTotals(inputTokens: 10, outputTokens: 2), costUSD: 0.5)
        let model = makeModel(files: [".grok/auth.json"], providerFacts: { $0 == "grok" ? facts : nil })
        XCTAssertNil(model.account(id: "grok")?.providerFacts)
        try await signIn(model, "grok")
        XCTAssertEqual(model.account(id: "grok")?.providerFacts, facts)
    }

    /// T2/T3: only an exit 0 that left a new or changed credential file is a
    /// login; the same file as before is said plainly, never as success.
    func testCredentialFileEvidenceNeedsExitZeroAndANewOrChangedFile() {
        typealias Model = AccountsModel
        XCTAssertEqual(
            Model.fileEvidence(outcome: .exited(0), before: nil, after: "1-10-5"),
            .newCredential)
        XCTAssertEqual(
            Model.fileEvidence(outcome: .exited(0), before: "1-10-5", after: "1-12-9"),
            .newCredential)
        XCTAssertEqual(
            Model.fileEvidence(outcome: .exited(0), before: "1-10-5", after: "1-10-5"),
            .unchangedCredential)
        XCTAssertEqual(Model.fileEvidence(outcome: .exited(0), before: nil, after: nil), .none)
        XCTAssertEqual(Model.fileEvidence(outcome: .exited(1), before: nil, after: "1-10-5"), .none)
        XCTAssertEqual(Model.fileEvidence(outcome: .cancelled, before: "a", after: "b"), .none)
        XCTAssertEqual(Model.fileEvidence(outcome: .timedOut, before: nil, after: "b"), .none)

        // A new file is still not a verified login: only a status command is.
        XCTAssertEqual(
            Model.loginMessage(name: "Grok", outcome: .exited(0), evidence: .newCredential),
            "Grok: Neue Anmeldung lokal erkannt.")
        XCTAssertEqual(
            Model.loginMessage(name: "Claude", outcome: .exited(0), evidence: .verified),
            "Claude: angemeldet.")
        XCTAssertEqual(
            Model.loginMessage(name: "Grok", outcome: .exited(0), evidence: .unchangedCredential),
            "Grok: Anmeldung beendet, keine neue Anmeldung erkannt. "
                + "Die vorhandene Anmeldung bleibt (lokal erkannt).")
        XCTAssertEqual(
            Model.loginMessage(name: "Grok", outcome: .cancelled, evidence: .none),
            "Grok: Anmeldung abgebrochen.")
    }

    /// The default fingerprint knows presence only, so an existing file after
    /// a login reads as unchanged, never as a new login.
    func testWithoutARealFingerprintAnExistingFileNeverReadsAsANewLogin() async throws {
        let model = makeModel(files: [".grok/auth.json"], loginOutcome: .exited(0))
        try await signIn(model, "grok")
        XCTAssertEqual(
            model.actionMessage(for: "grok"),
            "Grok: Anmeldung beendet, keine neue Anmeldung erkannt. "
                + "Die vorhandene Anmeldung bleibt (lokal erkannt).")
    }

    /// The detail sheet shows the result of its own account only.
    func testActionMessagesAreKeptPerAccount() async throws {
        let model = makeModel(files: [], loginOutcome: .cancelled)
        try await signIn(model, "grok")
        XCTAssertEqual(model.actionMessage(for: "grok"), "Grok: Anmeldung abgebrochen.")
        XCTAssertNil(model.actionMessage(for: "mimo"))
    }

    func testSignInHintOnlyForAConnectedCredentialFileAccount() {
        XCTAssertNil(AccountsModel.signInHint(connected: false, checksCredentialFile: true))
        XCTAssertNil(AccountsModel.signInHint(connected: true, checksCredentialFile: false))
        XCTAssertEqual(
            AccountsModel.signInHint(connected: true, checksCredentialFile: true)?
                .contains("neue Anmeldung"), true)
    }

    func testLoginMessagesNameWhatHappened() {
        XCTAssertEqual(
            AccountsModel.loginMessage(name: "Codex", outcome: .cancelled, signedIn: false),
            "Codex: Anmeldung abgebrochen.")
        // D-06: explicit cancellation wins even when the account was already signed in.
        XCTAssertEqual(
            AccountsModel.loginMessage(name: "Codex", outcome: .cancelled, signedIn: true),
            "Codex: Anmeldung abgebrochen.")
        // D-03: non-zero exit code surfaces the failure without leaking raw terminal output.
        XCTAssertEqual(
            AccountsModel.loginMessage(name: "Codex", outcome: .exited(1), signedIn: false),
            "Codex: Anmeldung fehlgeschlagen (Exit-Code 1).")
        XCTAssertEqual(
            AccountsModel.loginMessage(name: "Codex", outcome: .exited(0), signedIn: false),
            "Codex: Anmeldung nicht abgeschlossen.")
        XCTAssertEqual(
            AccountsModel.loginMessage(name: "Codex", outcome: .exited(1), signedIn: true),
            "Codex: angemeldet.")
    }

    /// D-08: double-clicking a terminal sign-in must not open two Terminal windows.
    func testDoubleClickOnTerminalSignInOpensOnlyOneTerminal() async {
        var openCount = 0
        var resumeFirst: CheckedContinuation<Bool, Never>?
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "qwen" ? "/usr/local/bin/qwen" : nil },
                runStatus: { _, _ in nil },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .launchFailed },
                openTerminal: { _, _, _ in
                    openCount += 1
                    return await withCheckedContinuation { continuation in
                        resumeFirst = continuation
                    }
                },
                now: { self.now }))
        let first = Task { await model.startTerminalSignIn("qwen") }
        await Task.yield()
        let secondResult = await model.startTerminalSignIn("qwen")
        XCTAssertFalse(secondResult, "second click while first is in flight must be ignored")
        XCTAssertEqual(openCount, 1)
        resumeFirst?.resume(returning: true)
        let firstResult = await first.value
        XCTAssertTrue(firstResult)
    }

    /// D-09: a throttled Muse refresh must keep `.notProvided` instead of
    /// reverting the card to `.noRecentValue`.
    func testMuseThrottledRefreshPreservesNotProvided() async {
        let clock = SettableClock(now)
        let museCalls = ReadCounter()
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "muse" ? "/usr/local/bin/muse" : nil },
                runStatus: { _, _ in nil },
                homeFileExists: { $0 == ".config/muse/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                museLiveQuota: { _ in
                    museCalls.count += 1
                    return MuseUsageQuota.Reading(windows: [], limitsProvided: false)
                },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { clock.value }))
        await model.performRefresh(force: true)
        XCTAssertEqual(museCalls.count, 1)
        XCTAssertEqual(model.account(id: "muse")?.quota, AccountQuotaState.notProvided)

        // Within the 60 s throttle window, a non-forced refresh must keep `.notProvided`.
        clock.value = clock.value.addingTimeInterval(10)
        await model.performRefresh(force: false)
        XCTAssertEqual(museCalls.count, 1)
        XCTAssertEqual(model.account(id: "muse")?.quota, AccountQuotaState.notProvided)
    }

    // MARK: Privacy: provider output never reaches a message

    /// What a provider CLI prints can name the account (an e-mail address, an
    /// organisation). Login and logout run the real runner around `/bin/sh`
    /// (no provider CLI, no network), printing a marker on stdout and stderr;
    /// the status commands answer with the marker in both streams too. No
    /// message the settings show may carry it, whatever the outcome.
    func testProviderCLIOutputNeverReachesTheActionMessages() async throws {
        let marker = "SECRET-OUTPUT"
        let now = self.now
        let world = LiveWorld(
            files: [".grok/auth.json"],
            status: [
                "claude": (0, #"{"loggedIn":true,"email":"SECRET-OUTPUT@example.invalid","subscriptionType":"max"}"#),
                "codex": (1, "Not logged in SECRET-OUTPUT"),
            ])
        let exitCodes = ExitCodes()
        func script(_ code: Int32) -> [String] {
            ["-c", "echo \(marker); echo \(marker) >&2; exit \(code)"]
        }
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { ["claude", "codex", "grok"].contains($0) ? "/bin/\($0)" : nil },
                runStatus: { path, _ in
                    world.status[URL(fileURLWithPath: path).lastPathComponent].map {
                        (exitCode: $0.0, stdout: $0.1, stderr: marker)
                    }
                },
                homeFileExists: { world.files.contains($0) },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, handle in
                    await CLILoginRunner.run(
                        executablePath: "/bin/sh", arguments: script(exitCodes.next()),
                        environment: [:], timeout: 10, handle: handle)
                },
                runLogout: { _, _, _ in
                    let outcome = await CLILoginRunner.run(
                        executablePath: "/bin/sh", arguments: script(exitCodes.next()),
                        environment: [:], timeout: 10)
                    world.files = []
                    return outcome
                },
                now: { now }))
        await model.performRefresh(force: true)

        var shown: [String] = []
        func collect() {
            shown += [model.lastActionMessage].compactMap { $0 }
            shown += model.accounts.compactMap { model.actionMessage(for: $0.id) }
        }
        exitCodes.set([0, 3, 0, 0, 1])
        try await signIn(model, "claude")  // exit 0, status says signed in
        collect()
        try await signIn(model, "codex")  // exit 3, status says signed out
        collect()
        try await signIn(model, "grok")  // exit 0, credential file unchanged
        collect()
        try await signOut(model, "claude")  // exit 0, status still signed in
        collect()
        try await signOut(model, "grok")  // exit 1, file gone
        collect()

        XCTAssertEqual(
            Set(shown.compactMap { $0.split(separator: ":").first.map(String.init) }),
            ["Claude", "Codex", "Grok"], "every path produced a message")
        XCTAssertEqual(exitCodes.remaining, 0, "every login and logout ran")
        for message in shown {
            XCTAssertFalse(message.contains(marker), "provider output leaked: \(message)")
            XCTAssertFalse(message.contains("example.invalid"), "account identity leaked: \(message)")
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 2, _ predicate: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() {
            if Date() > deadline {
                XCTFail("timed out")
                return
            }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

/// The status-line snapshot as the disk holds it right now.
final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: ClaudeQuotaSnapshot?
    init(_ snapshot: ClaudeQuotaSnapshot?) { self.snapshot = snapshot }
    var value: ClaudeQuotaSnapshot? {
        get { lock.lock(); defer { lock.unlock() }; return snapshot }
        set { lock.lock(); snapshot = newValue; lock.unlock() }
    }
}

/// A clock a test sets by hand (plan F10).
final class SettableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var value: Date {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

/// A clock that moves on by `step` on every read.
private final class SteppingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private let step: TimeInterval
    init(start: Date, step: TimeInterval) { current = start; self.step = step }
    func next() -> Date {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(step)
        return current
    }
}

private final class ReleaseFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Exit codes handed out to the scripted logins and logouts, in order.
private final class ExitCodes: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [Int32] = []
    func set(_ codes: [Int32]) { lock.lock(); self.codes = codes; lock.unlock() }
    func next() -> Int32 {
        lock.lock(); defer { lock.unlock() }
        return codes.isEmpty ? 0 : codes.removeFirst()
    }
    var remaining: Int { lock.lock(); defer { lock.unlock() }; return codes.count }
}

private final class LockedList<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []
    func append(_ item: Element) { lock.lock(); items.append(item); lock.unlock() }
    func removeFirst() -> Element? {
        lock.lock(); defer { lock.unlock() }
        return items.isEmpty ? nil : items.removeFirst()
    }
    var values: [Element] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Holds the first live read until released; later reads pass at once.
private final class LiveGate: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    var entered: Bool { lock.lock(); defer { lock.unlock() }; return calls > 0 }

    /// True for the first call, after `release()`.
    func firstCallWaits() async -> Bool {
        guard countCall() == 1 else { return false }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            park(continuation)
        }
        return true
    }

    private func countCall() -> Int {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        return calls
    }

    private func park(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        if released {
            lock.unlock()
            continuation.resume()
        } else {
            waiter = continuation
            lock.unlock()
        }
    }

    func release() {
        lock.lock()
        released = true
        let next = waiter
        waiter = nil
        lock.unlock()
        next?.resume()
    }
}

/// ADR-020, amendment 2026-10-08: the DeepSeek card shows the balance
/// difference since the first reading of this app run and the tokens of
/// live sessions on DeepSeek models. The baseline lives in memory only.
extension AccountsModelTests {
    private func deepSeekBalance(_ amount: String) -> String {
        #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"\#(amount)"}]}"#
    }

    func testBalanceDifferenceAppearsAfterTwoDecreasingReadings() async throws {
        let transport = FixedTransport()
        transport.body = deepSeekBalance("9.53")
        let model = makeModel(secrets: InMemorySecretStore(["deepseek": "sk-x"]), transport: transport)
        await model.performRefresh(force: true)
        XCTAssertNil(model.account(id: "deepseek")?.consumption, "the first reading is only the baseline")
        transport.body = deepSeekBalance("9.11")
        await model.performRefresh(force: true)
        let spent = try XCTUnwrap(model.account(id: "deepseek")?.consumption?.spentSinceAppStart.first)
        XCTAssertEqual(spent.currency, "USD")
        XCTAssertEqual(spent.amount, 0.42, accuracy: 0.000_001)
    }

    func testTopUpHidesTheBalanceDifference() async {
        let transport = FixedTransport()
        transport.body = deepSeekBalance("9.53")
        let model = makeModel(secrets: InMemorySecretStore(["deepseek": "sk-x"]), transport: transport)
        await model.performRefresh(force: true)
        transport.body = deepSeekBalance("19.53")
        await model.performRefresh(force: true)
        XCTAssertNil(model.account(id: "deepseek")?.consumption)
    }

    /// A new model instance, as after an app restart, starts without a
    /// baseline although the keychain is the same.
    func testBaselineIsNotCarriedIntoANewRun() async {
        let transport = FixedTransport()
        let secrets = InMemorySecretStore(["deepseek": "sk-x"])
        transport.body = deepSeekBalance("9.53")
        let first = makeModel(secrets: secrets, transport: transport)
        await first.performRefresh(force: true)
        transport.body = deepSeekBalance("9.11")
        await first.performRefresh(force: true)
        XCTAssertNotNil(first.account(id: "deepseek")?.consumption)

        let second = makeModel(secrets: secrets, transport: transport)
        await second.performRefresh(force: true)
        XCTAssertNil(second.account(id: "deepseek")?.consumption, "nothing was persisted")
    }

    func testSavingANewKeyStartsANewBaseline() async {
        let transport = FixedTransport()
        transport.body = deepSeekBalance("9.53")
        let model = makeModel(secrets: InMemorySecretStore(["deepseek": "sk-x"]), transport: transport)
        await model.performRefresh(force: true)
        transport.body = deepSeekBalance("4.00")
        _ = await model.saveAPIKey("sk-other", for: "deepseek")
        XCTAssertNil(
            model.account(id: "deepseek")?.consumption,
            "another key may be another account, so its balance is a new baseline")
    }

    func testRemovingTheKeyClearsTheConsumption() async {
        let transport = FixedTransport()
        transport.body = deepSeekBalance("9.53")
        let model = makeModel(secrets: InMemorySecretStore(["deepseek": "sk-x"]), transport: transport)
        await model.performRefresh(force: true)
        transport.body = deepSeekBalance("9.11")
        await model.performRefresh(force: true)
        model.removeAPIKey(for: "deepseek")
        XCTAssertNil(model.account(id: "deepseek")?.consumption)
    }

    func testDeepSeekCardAsksForDeepSeekModelTokensOnly() async throws {
        let transport = FixedTransport()
        transport.body = deepSeekBalance("9.53")
        let asked = PrefixLog()
        let totals = UsageTokenTotals(inputTokens: 1_200, outputTokens: 80)
        let model = makeModel(
            secrets: InMemorySecretStore(["deepseek": "sk-x", "openrouter": "sk-or-test"]),
            transport: transport,
            sessionModelTokens: { prefix in
                asked.prefixes.append(prefix)
                return prefix == "deepseek-" ? (totals, true) : nil
            })
        await model.performRefresh(force: true)
        let consumption = try XCTUnwrap(model.account(id: "deepseek")?.consumption)
        XCTAssertEqual(consumption.sessionTokens, totals)
        XCTAssertTrue(consumption.sessionTokensIncomplete)
        XCTAssertEqual(Set(asked.prefixes), ["deepseek-"])
        XCTAssertNil(model.account(id: "openrouter")?.consumption)
    }
}

@MainActor
private final class PrefixLog {
    var prefixes: [String] = []
}

// MARK: Keychain item per catalog account (ADR-021 §3)

extension AccountsModelTests {
    /// Every catalog account keeps its key in its own Keychain item, named
    /// by its id: `<id>#key` beside a checkable sign-in, the bare `<id>`
    /// otherwise. No two accounts share an item (ids carry neither `#` nor
    /// `@`, pinned in DomainCore), and instance 1 keeps the item names that
    /// items written before P8 use.
    func testEveryCatalogAccountKeepsItsKeyInItsOwnItem() {
        var items = Set<String>()
        for account in UsageAccountCatalog.all {
            let item = AccountsModel.keyItem(account)
            XCTAssertEqual(
                item, account.usesDedicatedKeyItem ? "\(account.id)#key" : account.id,
                account.id)
            XCTAssertTrue(
                items.insert(item).inserted,
                "two accounts would share the Keychain item \(item)")
            XCTAssertEqual(
                item,
                account.usesDedicatedKeyItem
                    ? AccountSecretSlot.apiKey.itemName(for: .first(account.id))
                    : AccountSecretSlot.default.itemName(for: .first(account.id)),
                "\(account.id): instance 1 keeps the item names items written before P8 use")
        }
    }

    // MARK: Wave 1A regressions (Antigravity, Muse, Hover Gates, P2.4, P8b)

    /// `/usage` is asked only after `agy models` confirmed the sign-in (signed
    /// out it would open the browser), and a check that gives no answer keeps
    /// the value while a stated sign-out removes it.
    func testAntigravityIsAskedOnlyWhenSignedInAndAFailedCheckKeepsItsValue() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(validatedPercent: 15, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let answers = AntigravityAnswers()
        answers.live = [window]
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "agy" ? "/usr/local/bin/agy" : nil },
                runStatus: { _, _ in answers.status },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                antigravitySnapshot: {
                    answers.snapshotAt.map { (windows: [window], observedAt: $0) }
                },
                antigravityLiveQuota: { _ in
                    answers.asked += 1
                    return answers.live
                },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        func quota() -> AccountQuotaState? { model.account(id: "antigravity")?.quota }

        answers.status = (1, "", "Error: Please sign in to view available models.")
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "antigravity")?.cliSignIn, .signedOut)
        XCTAssertEqual(answers.asked, 0)

        answers.status = (0, "a-model\tA Model\n", "")
        await model.performRefresh(force: true)
        XCTAssertEqual(quota(), .current(.windows([window]), observedAt: now))
        XCTAssertEqual(answers.asked, 1)

        answers.status = (1, "", "Error: timed out waiting for available models")
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "antigravity")?.cliSignIn, .checkFailed)
        XCTAssertEqual(quota(), .current(.windows([window]), observedAt: now))
        XCTAssertEqual(answers.asked, 1)

        answers.status = (1, "", "Error: Please sign in to view available models.")
        await model.performRefresh(force: true)
        XCTAssertEqual(quota(), .notConnected)

        // A snapshot from before the sign-out may be another account's.
        answers.live = nil
        answers.snapshotAt = now.addingTimeInterval(-60)
        answers.status = (1, "", "Error: timed out waiting for available models")
        await model.performRefresh(force: true)
        XCTAssertEqual(quota(), .notConnected, "an unchecked sign-in adds no snapshot")
        answers.status = (0, "a-model\tA Model\n", "")
        await model.performRefresh(force: true)
        XCTAssertEqual(quota(), .noRecentValue)
        answers.snapshotAt = now.addingTimeInterval(1)
        await model.performRefresh(force: true)
        XCTAssertEqual(quota(), .current(.windows([window]), observedAt: now.addingTimeInterval(1)))
    }

    private final class AntigravityAnswers: @unchecked Sendable {
        var status: (exitCode: Int32, stdout: String, stderr: String)?
        var asked = 0
        var live: [UsageWindow]?
        var snapshotAt: Date?
    }

    /// A failed save never costs a working organization key.
    func testAFailedOrganizationKeySaveLeavesTheWorkingPairAlone() async {
        let secrets = RecordingSecretStore(["grok#admin": "old-key", "grok#admin.team": "team_1"])
        let store = RefusingSecretStore(base: secrets, refused: ["grok#admin"])
        let model = makeModel(secrets: store)
        let saved = await model.saveOrganizationKey("new-key", teamID: "team_2", for: "grok")
        XCTAssertFalse(saved)
        XCTAssertEqual(secrets.stored("grok#admin"), "old-key")
        XCTAssertEqual(secrets.stored("grok#admin.team"), "team_1")

        let invalid = await model.saveOrganizationKey("bad key", teamID: "team_2", for: "grok")
        XCTAssertFalse(invalid)
        XCTAssertEqual(secrets.stored("grok#admin.team"), "team_1")
    }

    /// When even the rollback fails, the message says what to enter again.
    func testAFailedRollbackNamesTheTeamID() async {
        let secrets = RecordingSecretStore(["grok#admin": "old-key", "grok#admin.team": "team_1"])
        let store = RefusingSecretStore(
            base: secrets, refused: ["grok#admin"], refusedValues: ["team_1"])
        let model = makeModel(secrets: store)
        let saved = await model.saveOrganizationKey("new-key", teamID: "team_2", for: "grok")
        XCTAssertFalse(saved)
        XCTAssertEqual(secrets.stored("grok#admin"), "old-key")
        XCTAssertEqual(
            model.actionMessage(for: "grok"), "Grok: Nicht gespeichert. Team-ID bitte erneut eingeben.")
    }

    /// Removing a key takes nothing from the client's own value, also while
    /// the client's check gives no answer.
    func testRemovingAKeyAfterAFailedCheckKeepsTheClientsValue() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(validatedPercent: 15, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let answers = AntigravityAnswers()
        answers.live = [window]
        answers.status = (0, "a-model\tA Model\n", "")
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(["antigravity#key": "a-key"]),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "agy" ? "/usr/local/bin/agy" : nil },
                runStatus: { _, _ in answers.status },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                antigravityLiveQuota: { _ in answers.live },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await model.performRefresh(force: true)
        answers.status = (1, "", "Error: timed out waiting for available models")
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "antigravity")?.key, .stored)
        model.removeAPIKey(for: "antigravity")
        XCTAssertEqual(
            model.account(id: "antigravity")?.quota, .current(.windows([window]), observedAt: now))
    }

    func testAnUnreadableTeamIDBlocksASaveOnlyNextToAKey() async {
        let secrets = RecordingSecretStore(["grok#admin": "old-key", "grok#admin.team": "team_1"])
        secrets.broken = ["grok#admin.team"]
        let model = makeModel(secrets: secrets)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "grok")?.organization, .failed, "stays removable")
        let blocked = await model.saveOrganizationKey("new-key", teamID: "team_2", for: "grok")
        XCTAssertFalse(blocked)
        XCTAssertEqual(secrets.stored("grok#admin"), "old-key")
        XCTAssertEqual(secrets.stored("grok#admin.team"), "team_1")

        let leftover = RecordingSecretStore(["grok#admin.team": "team_1"])
        leftover.broken = ["grok#admin.team"]
        let fresh = makeModel(secrets: leftover)
        let saved = await fresh.saveOrganizationKey("new-key", teamID: "team_2", for: "grok")
        XCTAssertTrue(saved)
        XCTAssertEqual(leftover.stored("grok#admin"), "new-key")
    }

    /// Task 1: Antigravity and Muse quota hooks wire cleanly into AccountsModel.
    func testAntigravityAndMuseQuotaHooksPopulateCurrentReadings() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let agyWindow = try XCTUnwrap(
            UsageWindow(validatedPercent: 15, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let museWindow = try XCTUnwrap(
            UsageWindow(validatedPercent: 40, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "agy" || $0 == "muse" ? "/usr/local/bin/\($0)" : nil },
                runStatus: { path, arguments in
                    path.hasSuffix("/agy") && arguments == ["models"] ? (0, "a-model\tA Model\n", "") : nil
                },
                homeFileExists: { $0 == ".config/muse/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                antigravitySnapshot: { ([agyWindow], now.addingTimeInterval(1)) },
                museLiveQuota: { _ in MuseUsageQuota.Reading(windows: [museWindow]) },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await model.performRefresh(force: true)

        XCTAssertEqual(model.account(id: "antigravity")?.cliSignIn, .signedIn(plan: nil))
        XCTAssertEqual(
            model.account(id: "antigravity")?.quota,
            .current(.windows([agyWindow]), observedAt: now.addingTimeInterval(1)))
        XCTAssertEqual(model.account(id: "muse")?.cliSignIn, .credentialFound)
        XCTAssertEqual(
            model.account(id: "muse")?.quota,
            .current(.windows([museWindow]), observedAt: now))
    }

    /// D-02: `muse usage --json` answering `allowance: null, reason: "no_allowance"`
    /// surfaces `.notProvided` through `AccountsModel`, distinct from a timeout
    /// (`.noRecentValue`) or a missing CLI (`.notConnected`).
    func testMuseNoAllowanceSurfacesNotProvidedAndMissingCLISurfacesNotConnected() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let noAllowancePayload = Data(
            #"{"schemaVersion":1,"allowance":null,"reason":"no_allowance","hint":null}"#.utf8)
        let parsed = MuseUsageQuota.parse(output: noAllowancePayload)
        guard case .reading(let reading)? = parsed else {
            return XCTFail("expected no_allowance reading")
        }

        let noAllowanceModel = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "muse" ? "/usr/local/bin/muse" : nil },
                runStatus: { _, _ in nil },
                homeFileExists: { $0 == ".config/muse/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                museLiveQuota: { _ in reading },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await noAllowanceModel.performRefresh(force: true)
        XCTAssertEqual(noAllowanceModel.account(id: "muse")?.quota, .notProvided)

        let timeoutModel = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "muse" ? "/usr/local/bin/muse" : nil },
                runStatus: { _, _ in nil },
                homeFileExists: { $0 == ".config/muse/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                museLiveQuota: { _ in nil },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await timeoutModel.performRefresh(force: true)
        XCTAssertEqual(timeoutModel.account(id: "muse")?.quota, .noRecentValue)

        let missingCLIModel = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                museLiveQuota: { _ in reading },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await missingCLIModel.performRefresh(force: true)
        XCTAssertEqual(missingCLIModel.account(id: "muse")?.signIn, .clientMissing)
        XCTAssertEqual(missingCLIModel.account(id: "muse")?.quota, .notConnected)
    }

    /// Phase 2 non-invocation guarantee: refreshing Overview or Providers
    /// never invokes `grok usage` or `grok leader` (which would spawn/attach
    /// to Grok's background service).
    func testGrokRefreshNeverInvokesGrokUsageOrLeaderSubcommands() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lock = NSLock()
        var recorded: [(path: String, args: [String])] = []
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "grok" ? "/usr/local/bin/grok" : nil },
                runStatus: { path, args in
                    lock.withLock { recorded.append((path, args)) }
                    return nil
                },
                homeFileExists: { $0 == ".grok/auth.json" },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { path, args, _, _ in
                    lock.withLock { recorded.append((path, args)) }
                    return .launchFailed
                },
                now: { now }))
        model.surfaceDidOpen("panel.usage")
        model.surfaceDidOpen("settings.providers")
        await model.performRefresh(force: true)
        model.surfaceDidClose("panel.usage")
        model.surfaceDidClose("settings.providers")

        let calls = lock.withLock { recorded }
        let forbidden = calls.filter { call in
            call.path.hasSuffix("/grok")
                && (call.args.first == "usage" || call.args.first == "leader")
        }
        XCTAssertTrue(forbidden.isEmpty, "grok usage/leader must never be invoked: \(forbidden)")
        XCTAssertEqual(model.account(id: "grok")?.quota, .notProvided)
    }

    /// Phase 3 (OpenCode Go): no-key state makes zero network requests; key-only
    /// fetches Go windows; removing the key clears cached meters immediately even
    /// if an in-flight request completes afterward; closing the last visible
    /// surface stops polling.
    func testOpenCodeGoNoKeyZeroRequestsAndKeyRemovalClearsMeters() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let validGoJSON = Data(
            """
            {
              "usage": {
                "rolling": { "status": "ok", "percent": 5, "resetsAt": "2026-11-25T17:15:45.084Z" },
                "weekly":  { "status": "rate-limited", "percent": 100, "resetsAt": "2026-11-30T00:00:00Z" },
                "monthly": { "status": "ok", "percent": 40, "resetsAt": "2026-12-01T00:00:00Z" }
              }
            }
            """.utf8)
        final class OpenCodeGateTransport: AccountHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private let body: Data
            private var hold = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            private var calls = 0
            init(body: Data) { self.body = body }
            var callCount: Int { lock.withLock { calls } }
            func setHold(_ value: Bool) { lock.withLock { hold = value } }
            func releaseAll() {
                let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
                    hold = false
                    let copy = waiters
                    waiters.removeAll()
                    return copy
                }
                pending.forEach { $0.resume() }
            }
            func get(_ url: URL, bearerToken: String) async throws -> (status: Int, body: Data) {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let shouldResumeNow: Bool = lock.withLock {
                        calls += 1
                        if hold {
                            waiters.append(c)
                            return false
                        }
                        return true
                    }
                    if shouldResumeNow {
                        c.resume()
                    }
                }
                return (200, body)
            }
        }
        let transport = OpenCodeGateTransport(body: validGoJSON)
        let secrets = InMemorySecretStore()
        let model = AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: transport),
                executablePath: { $0 == "opencode" ? "/usr/local/bin/opencode" : nil },
                runStatus: { path, args in
                    path.hasSuffix("/opencode") && args == ["auth", "list"]
                        ? (0, "● OpenCode Zen\n", "") : nil
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))

        // 1. CLI signed in without API key: zero quota requests, `.notConnected`.
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: "opencode")?.cliSignIn, .signedIn(plan: nil))
        XCTAssertEqual(model.account(id: "opencode")?.quota, .notConnected)
        XCTAssertEqual(transport.callCount, 0, "no API key means zero Go quota requests")

        // 2. Save Go API key under `"opencode#key"`: fetches Go windows.
        let saved = await model.saveAPIKey("oc-go-key-1", for: "opencode")
        XCTAssertTrue(saved)
        XCTAssertEqual(transport.callCount, 1)
        if case .current(.goPlanWindows, _)? = model.account(id: "opencode")?.quota {
        } else {
            XCTFail("expected goPlanWindows after saving OpenCode key, got \(String(describing: model.account(id: "opencode")?.quota))")
        }

        // 3. Remove key while a forced refresh is in flight: cached meters clear
        // immediately and the stale in-flight reply is ignored.
        transport.setHold(true)
        let inFlight = Task { await model.performRefresh(force: true) }
        let deadline = Date().addingTimeInterval(5)
        while transport.callCount < 2, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(transport.callCount, 2, "second fetch must be in flight before removing key")
        model.removeAPIKey(for: "opencode")
        XCTAssertEqual(model.account(id: "opencode")?.quota, .notConnected)
        transport.releaseAll()
        await inFlight.value
        XCTAssertEqual(
            model.account(id: "opencode")?.quota, .notConnected,
            "stale in-flight reply must not restore removed key's meters")

        // 4. Dual-surface lifecycle: closing one keeps polling open; closing both stops it.
        model.surfaceDidOpen("panel.usage")
        model.surfaceDidOpen("settings.providers")
        XCTAssertTrue(model.hasOpenSurface)
        model.surfaceDidClose("panel.usage")
        XCTAssertTrue(model.hasOpenSurface)
        model.surfaceDidClose("settings.providers")
        XCTAssertFalse(model.hasOpenSurface)
    }

    /// Task 4: hoverQuotaGate enforces signedOut, Claude no-limit/Console API,
    /// and Codex API-key suppression, and Codex API-key login reports `.notProvided`.
    func testHoverQuotaGateEnforcesSignedOutAndAPIKeySuppression() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { "/usr/local/bin/\($0)" },
                runStatus: { path, _ in
                    if path.hasSuffix("/claude") {
                        return (0, #"{"loggedIn":true,"authMethod":"api_key"}"#, "")
                    }
                    if path.hasSuffix("/codex") {
                        return (0, "Logged in using an API key", "")
                    }
                    return nil
                },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .launchFailed },
                now: { now }))
        await model.performRefresh(force: true)

        XCTAssertEqual(model.hoverQuotaGate(forClientProvider: "claude-code"), .suppressSubscriptionUseTokens)
        XCTAssertEqual(model.hoverQuotaGate(forClientProvider: "codex"), .suppressSubscriptionUseTokens)
        XCTAssertEqual(model.account(id: "codex")?.quota, .notProvided)
    }

    /// Task 4: `syncLiveProviderFacts` pushes Grok local facts into AccountsModel immediately.
    func testSyncLiveProviderFactsUpdatesGrokImmediately() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var currentFacts: UsageProviderFacts?
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { _ in nil },
                runStatus: { _, _ in nil },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                providerFacts: { $0 == "grok" ? currentFacts : nil },
                runLogin: { _, _, _, _ in .launchFailed }))
        XCTAssertNil(model.account(id: "grok")?.providerFacts)

        currentFacts = UsageProviderFacts(
            totals: UsageTokenTotals(inputTokens: 1200, outputTokens: 300),
            rateLimitedAt: now)
        model.syncLiveProviderFacts()
        XCTAssertEqual(model.account(id: "grok")?.providerFacts, currentFacts)
    }

    /// P2.4: `codexLogs` runs off `@MainActor` inside `Task.detached`.
    func testCodexLogsRunsOffMainThread() async {
        final class ThreadFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var ranOnMain: Bool?
            func record(_ isMain: Bool) { lock.withLock { ranOnMain = isMain } }
            var value: Bool? { lock.withLock { ranOnMain } }
        }
        let flag = ThreadFlag()
        let model = AccountsModel(
            environment: .init(
                secrets: InMemorySecretStore(),
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { $0 == "codex" ? "/usr/local/bin/codex" : nil },
                runStatus: { _, _ in (0, "Logged in using ChatGPT", "") },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                codexLogs: {
                    flag.record(Thread.isMainThread)
                    return CodexQuotaFile.Report()
                },
                runLogin: { _, _, _, _ in .launchFailed }))
        await model.performRefresh(force: true)
        XCTAssertEqual(flag.value, false, "CodexQuotaFile.report must run off MainActor")
    }

    /// P8b: adding and removing instances persists to SettingsStore, isolates
    /// Keychain slots, passes root environment overlays (`GROK_HOME`, `CODEX_HOME`),
    /// and resolves direct-layout credential paths (`$GROK_HOME/auth.json`).
    func testP8bMultiAccountAddCheckKeychainAndRemove() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-p8b-accounts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(backing: PlistFileKeyValueStore(url: dir.appendingPathComponent("prefs.plist")))
        let secrets = InMemorySecretStore()
        var statusOverlays: [[String: String]] = []
        var checkedPaths: [String] = []
        let model = AccountsModel(
            environment: .init(
                secrets: secrets,
                fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                executablePath: { "/usr/local/bin/\($0)" },
                runStatus: { _, _ in (0, "Logged in using ChatGPT", "") },
                homeFileExists: { _ in false },
                claudeSnapshot: { nil },
                codexWindows: { nil },
                runLogin: { _, _, _, _ in .launchFailed },
                settingsStore: store,
                managedRootsApplicationSupport: dir,
                providerHomePath: dir.appendingPathComponent("home").path,
                tokenSeparationVerifiedProviders: ["grok", "codex"],
                runStatusWithEnvironment: { _, _, overlay in
                    statusOverlays.append(overlay)
                    return (0, "Logged in using ChatGPT", "")
                },
                fileExistsAtPath: { path in
                    checkedPaths.append(path)
                    return path.hasSuffix("/grok@2/auth.json")
                }))

        let grok2 = try XCTUnwrap(model.addAccountInstance(provider: "grok", label: "Team"))
        XCTAssertEqual(grok2.id, "grok@2")
        XCTAssertEqual(grok2.displayName, "Grok · Team")
        XCTAssertTrue(grok2.isRootRemovable)
        let grok2Root = try XCTUnwrap(grok2.rootPath)
        XCTAssertEqual(
            AccountsModel.resolvedCredentialPath(
                relativePath: ".grok/auth.json", rootPath: grok2Root, layout: .direct),
            URL(fileURLWithPath: grok2Root).appendingPathComponent("auth.json").path)

        let codex2 = try XCTUnwrap(model.addAccountInstance(provider: "codex", label: "Arbeit"))
        XCTAssertEqual(codex2.id, "codex@2")
        let codex2Root = try XCTUnwrap(codex2.rootPath)

        // Default-root collision is rejected.
        XCTAssertNil(
            model.addAccountInstance(
                provider: "codex", label: "Dup",
                adoptedRootPath: dir.appendingPathComponent("home/.codex").path))

        await model.performRefresh(force: true)
        XCTAssertTrue(checkedPaths.contains(where: { $0.hasSuffix("/grok@2/auth.json") }))
        XCTAssertEqual(model.account(id: "grok@2")?.cliSignIn, .credentialFound)
        XCTAssertTrue(statusOverlays.contains(["CODEX_HOME": codex2Root]))

        // Keychain slot isolation: instance 2 writes to `codex@2#key`, never `codex#key`.
        let saved = await model.saveAPIKey("sk-second-instance-key", for: "codex@2")
        XCTAssertTrue(saved)
        XCTAssertEqual(secrets.read("codex@2#key", policy: .noninteractive), .value("sk-second-instance-key"))
        XCTAssertEqual(secrets.read("codex#key", policy: .noninteractive), .missing)

        // Removal clears Keychain items, registry entry, and managed root when requested.
        XCTAssertTrue(model.removeAccountInstance(id: "codex@2", removeManagedRoot: true))
        XCTAssertNil(model.account(id: "codex@2"))
        XCTAssertEqual(secrets.read("codex@2#key", policy: .noninteractive), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: codex2Root))
        XCTAssertEqual(
            store.accountInstances(home: dir.appendingPathComponent("home").path).instances.map(\.instance.rawValue),
            ["grok@2"])
    }

    func testClaudeAccountRootsStayIsolatedAcrossRefreshRelaunchAndRemoval() async throws {
        try await checkAccountRootIsolation(
            provider: "claude", variable: "CLAUDE_CONFIG_DIR",
            statusArguments: ["auth", "status"], logoutArguments: ["auth", "logout"],
            signedOut: (1, #"{"loggedIn":false}"#, ""),
            primaryOutput: #"{"loggedIn":true,"subscriptionType":"pro"}"#,
            secondaryOutput: #"{"loggedIn":true,"subscriptionType":"max"}"#,
            primaryState: .signedIn(plan: "Pro"), secondaryState: .signedIn(plan: "Max"))
    }

    func testCodexAccountRootsStayIsolatedAcrossRefreshRelaunchAndRemoval() async throws {
        try await checkAccountRootIsolation(
            provider: "codex", variable: "CODEX_HOME",
            statusArguments: ["login", "status"], logoutArguments: ["logout"],
            signedOut: (1, "", "Not logged in"),
            primaryOutput: "Logged in using ChatGPT", secondaryOutput: "Logged in using an API key",
            primaryState: .signedIn(plan: "ChatGPT"), secondaryState: .signedIn(plan: "API-Schlüssel"))
    }

    func testGrokAccountRootsStayIsolatedAcrossRefreshRelaunchAndRemoval() async throws {
        try await checkAccountRootIsolation(
            provider: "grok", variable: "GROK_HOME",
            statusArguments: nil, logoutArguments: ["logout"], signedOut: nil,
            primaryOutput: "primary fixture", secondaryOutput: "secondary fixture",
            primaryState: .credentialFound, secondaryState: .credentialFound)
    }

    private func checkAccountRootIsolation(
        provider: String, variable: String, statusArguments: [String]?, logoutArguments: [String],
        signedOut: AccountsModel.Environment.StatusResult?, primaryOutput: String, secondaryOutput: String,
        primaryState: AccountSignInState, secondaryState: AccountSignInState
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-account-roots-\(UUID().uuidString)")
        let home = directory.appendingPathComponent("home")
        let primaryRoot = home.appendingPathComponent(".\(provider)")
        try FileManager.default.createDirectory(at: primaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let preferences = directory.appendingPathComponent("prefs.plist")
        let secrets = InMemorySecretStore()
        let transport = FixedTransport()
        let executable = "/fixtures/bin/\(provider)"
        var secondaryPaths: Set<String> = []
        func fixture(at root: URL) -> URL { root.appendingPathComponent("auth.json") }
        func status(path: String, arguments: [String], root: URL) -> AccountsModel.Environment.StatusResult? {
            XCTAssertEqual(path, executable)
            XCTAssertEqual(arguments, statusArguments)
            guard let output = try? String(contentsOf: fixture(at: root), encoding: .utf8) else { return signedOut }
            return provider == "codex" ? (0, "", output) : (0, output, "")
        }
        func makeModel() -> AccountsModel {
            AccountsModel(
                environment: .init(
                    secrets: secrets,
                    fetcher: AccountBalanceFetcher(transport: transport),
                    executablePath: { $0 == provider ? executable : nil },
                    runStatus: { status(path: $0, arguments: $1, root: primaryRoot) },
                    homeFileExists: { FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path) },
                    claudeSnapshot: { nil },
                    codexWindows: { nil },
                    runLogin: { _, _, _, _ in .launchFailed },
                    runLogout: { _, _, _ in
                        XCTFail("Secondary logout used the primary runner")
                        return .launchFailed
                    },
                    settingsStore: SettingsStore(backing: PlistFileKeyValueStore(url: preferences)),
                    managedRootsApplicationSupport: directory,
                    providerHomePath: home.path,
                    tokenSeparationVerifiedProviders: [provider],
                    runStatusWithEnvironment: { path, arguments, overlay in
                        guard let root = overlay[variable], secondaryPaths.contains(root), overlay.count == 1 else {
                            XCTFail("Invalid status root overlay: \(overlay)")
                            return nil
                        }
                        return status(path: path, arguments: arguments, root: URL(fileURLWithPath: root))
                    },
                    runLogoutWithEnvironment: { path, arguments, command, overlay in
                        XCTAssertEqual(path, executable)
                        XCTAssertEqual(command, provider)
                        XCTAssertEqual(arguments, logoutArguments)
                        guard let root = overlay[variable], secondaryPaths.contains(root), overlay.count == 1 else {
                            XCTFail("Invalid logout root overlay: \(overlay)")
                            return .launchFailed
                        }
                        do {
                            try FileManager.default.removeItem(at: fixture(at: URL(fileURLWithPath: root)))
                            return .exited(0)
                        } catch {
                            XCTFail("Could not remove logout fixture: \(error)")
                            return .launchFailed
                        }
                    }))
        }

        try primaryOutput.write(to: fixture(at: primaryRoot), atomically: true, encoding: .utf8)
        let model = makeModel()
        let secondary = try XCTUnwrap(model.addAccountInstance(provider: provider, label: "Secondary"))
        let sibling = try XCTUnwrap(model.addAccountInstance(provider: provider, label: "Sibling"))
        XCTAssertEqual(model.instances(of: provider).map(\.id), [provider, "\(provider)@2", "\(provider)@3"])
        let secondaryRoot = URL(fileURLWithPath: try XCTUnwrap(secondary.rootPath))
        let siblingRoot = URL(fileURLWithPath: try XCTUnwrap(sibling.rootPath))
        secondaryPaths = [secondaryRoot.path, siblingRoot.path]
        XCTAssertEqual(secondaryPaths.count, 2)
        XCTAssertFalse(secondaryPaths.contains(primaryRoot.path))
        try primaryOutput.write(to: fixture(at: siblingRoot), atomically: true, encoding: .utf8)

        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: provider)?.cliSignIn, primaryState)
        XCTAssertEqual(model.account(id: secondary.id)?.cliSignIn, .signedOut)
        XCTAssertEqual(model.account(id: secondary.id)?.quota, .notConnected)
        XCTAssertEqual(model.account(id: sibling.id)?.cliSignIn, primaryState)

        try secondaryOutput.write(to: fixture(at: secondaryRoot), atomically: true, encoding: .utf8)
        await model.performRefresh(force: true)
        XCTAssertEqual(model.account(id: secondary.id)?.cliSignIn, secondaryState)

        let reopened = makeModel()
        XCTAssertEqual(reopened.instances(of: provider).map(\.id), [provider, secondary.id, sibling.id])
        XCTAssertEqual(reopened.account(id: secondary.id)?.rootPath, secondaryRoot.path)
        XCTAssertEqual(reopened.account(id: sibling.id)?.rootPath, siblingRoot.path)
        await reopened.performRefresh(force: true)
        XCTAssertEqual(reopened.account(id: provider)?.cliSignIn, primaryState)
        XCTAssertEqual(reopened.account(id: secondary.id)?.cliSignIn, secondaryState)
        XCTAssertEqual(reopened.account(id: sibling.id)?.cliSignIn, primaryState)

        XCTAssertTrue(reopened.canSignOut(secondary.id))
        reopened.startCLISignOut(secondary.id)
        XCTAssertTrue(reopened.signingOut.contains(secondary.id))
        await waitUntil { reopened.actionMessage(for: secondary.id) == "\(secondary.displayName): abgemeldet." }
        await reopened.performRefresh(force: true)
        XCTAssertEqual(reopened.account(id: secondary.id)?.cliSignIn, .signedOut)
        XCTAssertEqual(reopened.account(id: provider)?.cliSignIn, primaryState)
        XCTAssertEqual(reopened.account(id: sibling.id)?.cliSignIn, primaryState)

        for id in [provider, secondary.id, sibling.id] {
            try secrets.setSecret("fixture-\(id)", for: "\(id)#key")
        }
        XCTAssertTrue(reopened.removeAccountInstance(id: secondary.id, removeManagedRoot: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondaryRoot.path))
        XCTAssertEqual(secrets.read("\(secondary.id)#key", policy: .noninteractive), .missing)

        let afterRemoval = makeModel()
        await afterRemoval.performRefresh(force: true)
        XCTAssertEqual(afterRemoval.instances(of: provider).map(\.id), [provider, sibling.id])
        for (id, root) in [(provider, primaryRoot), (sibling.id, siblingRoot)] {
            XCTAssertEqual(try String(contentsOf: fixture(at: root), encoding: .utf8), primaryOutput)
            XCTAssertEqual(afterRemoval.account(id: id)?.cliSignIn, primaryState)
            XCTAssertEqual(secrets.read("\(id)#key", policy: .noninteractive), .value("fixture-\(id)"))
        }
        XCTAssertEqual(transport.calls, 0)
    }

    /// Review follow-up (P8b entry condition): a sign-in root provider offers
    /// no further account until its token separation is recorded as verified,
    /// and a removed account's number (and root, and sign-in) is never handed
    /// to the next one.
    func testSignInRootProvidersNeedVerifiedTokenSeparationAndNumbersAreNeverReused() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-p8b-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(
            backing: PlistFileKeyValueStore(url: dir.appendingPathComponent("prefs.plist")))
        func makeModel(verified: Set<String>) -> AccountsModel {
            AccountsModel(
                environment: .init(
                    secrets: InMemorySecretStore(),
                    fetcher: AccountBalanceFetcher(transport: FixedTransport()),
                    executablePath: { _ in nil },
                    runStatus: { _, _ in nil },
                    homeFileExists: { _ in false },
                    claudeSnapshot: { nil },
                    codexWindows: { nil },
                    runLogin: { _, _, _, _ in .launchFailed },
                    settingsStore: store,
                    managedRootsApplicationSupport: dir,
                    providerHomePath: dir.appendingPathComponent("home").path,
                    tokenSeparationVerifiedProviders: verified))
        }

        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let qwen = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "qwen"))
        let gated = makeModel(verified: [])
        XCTAssertFalse(gated.canAddInstance(to: claude))
        XCTAssertTrue(gated.canAddInstance(to: qwen), "a key-only provider has no token to separate")
        XCTAssertNil(gated.addAccountInstance(provider: "claude", label: "Arbeit"))

        // A successful client check must never unlock another provider.
        let providers = ["claude", "codex", "grok"]
        for verified in providers {
            let model = makeModel(verified: [verified])
            for provider in providers {
                let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: provider))
                XCTAssertFalse(gated.canAddInstance(to: descriptor))
                XCTAssertEqual(model.canAddInstance(to: descriptor), provider == verified)
            }
        }

        let open = makeModel(verified: ["claude"])
        let first = try XCTUnwrap(open.addAccountInstance(provider: "claude", label: "Arbeit"))
        XCTAssertEqual(first.id, "claude@2")
        XCTAssertTrue(open.removeAccountInstance(id: "claude@2", removeManagedRoot: false))
        let second = try XCTUnwrap(open.addAccountInstance(provider: "claude", label: "Team"))
        XCTAssertEqual(second.id, "claude@3")
        XCTAssertNotEqual(first.rootPath, second.rootPath)

        let missingAdopted = dir.appendingPathComponent("does-not-exist")
        XCTAssertNil(
            open.addAccountInstance(
                provider: "claude", label: "Missing", adoptedRootPath: missingAdopted.path))

        let realAdopted = dir.appendingPathComponent("real-adopted-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: realAdopted, withIntermediateDirectories: true)
        let symlinkAdopted = dir.appendingPathComponent("symlink-adopted-claude")
        try FileManager.default.createSymbolicLink(at: symlinkAdopted, withDestinationURL: realAdopted)
        XCTAssertNil(
            open.addAccountInstance(
                provider: "claude", label: "Symlink", adoptedRootPath: symlinkAdopted.path))

        let validAdopted = try XCTUnwrap(
            open.addAccountInstance(
                provider: "claude", label: "Adopted", adoptedRootPath: realAdopted.path))
        XCTAssertFalse(validAdopted.isRootRemovable)
    }
}
