import XCTest
import DomainCore
import SessionStoreKit
import UIModel
import SessionSourceKit
@testable import AppCore

/// The hover card's usage section equals the usage overview (owner request
/// 2026-10-06): same metrics, same age rules, tokens only in API mode or for
/// providers without a subscription quota.
extension AppModelTests {
    private var utc: TimeZone { TimeZone(identifier: "UTC")! }

    private func hoverModel(
        keys: [SessionKey],
        mode: UsageAccountMode = .auto,
        accountQuota: @escaping @MainActor (String) -> (windows: [UsageWindow], observedAt: Date)? = { _ in nil },
        accountQuotaPolicy: @escaping @MainActor (String) -> AccountHoverQuotaGate = { _ in .unchecked }
    ) async -> (AppModel, AsyncStream<[String: SessionUsageSample]>.Continuation) {
        var initial = MonitorState.empty
        for key in keys {
            initial.sessions[key.storageKey] = liveRecord(
                key: key, cwd: "/tmp/proj-project", activity: .working, at: base)
        }
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(initial: initial), now: { self.base }),
            diagnostics: inputs(), now: { self.base }, usageStream: stream,
            usageAccountMode: { _ in mode },
            accountQuotaWindows: accountQuota,
            accountQuotaPolicy: accountQuotaPolicy,
            timeZone: utc)
        await model.start()
        return (model, continuation)
    }

    func testWindowPastItsResetReadsUnknownOverAnEmptyDimmedBar() async throws {
        let (model, continuation) = await hoverModel(keys: [key])
        let past = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 95, windowMinutes: 300,
                resetsAt: base.addingTimeInterval(-60)))
        let week = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 40, windowMinutes: 10_080,
                resetsAt: base.addingTimeInterval(86_400)))
        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [past, week],
                quotaObservedAt: base.addingTimeInterval(-2 * 3_600), observedAt: base)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .subscription })

        let usage = try XCTUnwrap(model.rows.first?.usage)
        XCTAssertEqual(
            usage.metrics.map(\.value), ["Unbekannt", "60 % übrig"],
            "never the old share, never 100 %")
        XCTAssertEqual(usage.metrics.first?.detail, "Neues Fenster seit 00:15, Stand folgt")
        XCTAssertEqual(usage.metrics.first?.remainingFraction, 0, "the bar stays, empty")
        XCTAssertEqual(usage.metrics.map(\.isStale), [true, true])
        // The hover shows exactly what the overview shows for this reading.
        let overview = UsageOverviewPresenter.readingMetrics(
            .windows([past, week]), observedAt: base.addingTimeInterval(-2 * 3_600),
            timeZone: utc, now: base)
        XCTAssertEqual(usage.metrics, overview.map(SessionUsageMetric.init))
        model.stop()
        continuation.finish()
    }

    func testNewerAccountReadingWinsOverAnOlderSessionSample() async throws {
        let sampleWindow = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: base.addingTimeInterval(600)))
        let accountWindow = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: base.addingTimeInterval(600)))
        let (model, continuation) = await hoverModel(
            keys: [key],
            accountQuota: { providerID in
                providerID == "claude-code"
                    ? ([accountWindow], self.base.addingTimeInterval(-60)) : nil
            })
        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [sampleWindow],
                quotaObservedAt: base.addingTimeInterval(-600), observedAt: base)
        ])
        // Ingestion barrier: the sample has landed and been projected.
        await waitUntil({ model.liveUsageFacts(providerID: "claude-code") != nil })

        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["70 % übrig"])
        model.stop()
        continuation.finish()
    }

    func testNewerSessionSampleWinsOverAnOlderAccountReading() async throws {
        let sampleWindow = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: base.addingTimeInterval(600)))
        let accountWindow = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: base.addingTimeInterval(600)))
        let (model, continuation) = await hoverModel(
            keys: [key],
            accountQuota: { _ in
                ([accountWindow], self.base.addingTimeInterval(-3_600))
            })
        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [sampleWindow],
                quotaObservedAt: base.addingTimeInterval(-60), observedAt: base)
        ])
        // Ingestion barrier: the sample has landed and been projected.
        await waitUntil({ model.liveUsageFacts(providerID: "claude-code") != nil })

        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["90 % übrig"])
        model.stop()
        continuation.finish()
    }

    func testAccountReadingAloneFillsTheCardForACodexSession() async throws {
        let codexKey = SessionKey(provider: "codex", providerSessionID: "c-hover")
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 20, windowMinutes: 10_080,
                resetsAt: base.addingTimeInterval(86_400)))
        let (model, continuation) = await hoverModel(
            keys: [codexKey],
            accountQuota: { providerID in
                providerID == "codex" ? ([window], self.base.addingTimeInterval(-30 * 60)) : nil
            })
        // No session sample at all: the overview's reading still shows.
        await waitUntil({ model.rows.first?.usage?.kind == .subscription })

        let usage = try XCTUnwrap(model.rows.first?.usage)
        XCTAssertEqual(usage.metrics.map(\.label), ["Wochenlimit"])
        XCTAssertEqual(usage.metrics.map(\.isStale), [true])
        XCTAssertEqual(usage.ageText, "Stand: 31.12. um 23:46 Uhr")
        XCTAssertEqual(
            usage.note,
            UsageOverviewPresenter.staleSubscriptionHint(for: .codexRollout))
        model.stop()
        continuation.finish()
    }

    func testFutureDatedQuotaIsRefused() async throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: base.addingTimeInterval(3_600)))
        let (model, continuation) = await hoverModel(
            keys: [key],
            accountQuota: { _ in
                ([window], self.base.addingTimeInterval(10 * 60))
            })
        continuation.yield([
            key.storageKey: usageSample(
                input: 10, derived: .subscription, windows: [window],
                quotaObservedAt: base.addingTimeInterval(10 * 60), observedAt: base)
        ])
        // Ingestion barrier: the sample has landed and been projected.
        await waitUntil({ model.liveUsageFacts(providerID: "claude-code") != nil })

        XCTAssertEqual(model.rows.first?.usage?.kind, .unavailable)
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["nicht verfügbar"])
        model.stop()
        continuation.finish()
    }

    func testAPIModeShowsTokensEvenWithAQuotaAround() async throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: base.addingTimeInterval(600)))
        let (model, continuation) = await hoverModel(keys: [key], mode: .api)
        continuation.yield([
            key.storageKey: usageSample(
                input: 2_000, derived: .subscription, windows: [window])
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens })

        XCTAssertEqual(model.rows.first?.usage?.kind, .tokens)
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["2.0k in · 0 out"])
        model.stop()
        continuation.finish()
    }

    func testAPIModeWithoutTokenSourceSaysTheProviderReportsNone() async throws {
        let deepSeekKey = SessionKey(provider: "deepseek", providerSessionID: "d1")
        let (model, continuation) = await hoverModel(keys: [deepSeekKey], mode: .api)
        await waitUntil({ model.rows.first?.usage != nil })

        let row = try XCTUnwrap(model.rows.first)
        let provider = row.providerName.isEmpty ? "Anbieter" : row.providerName
        XCTAssertEqual(row.usage?.kind, .unavailable)
        XCTAssertEqual(row.usage?.metrics.map(\.label), ["Tokens"])
        XCTAssertEqual(row.usage?.metrics.map(\.value), ["von \(provider) nicht gemeldet"])
        model.stop()
        continuation.finish()
    }

    func testAutoKeepsTokensForAProviderWithoutSubscriptionQuota() async throws {
        let grokKey = SessionKey(provider: "grok", providerSessionID: "g1")
        let (model, continuation) = await hoverModel(keys: [grokKey])
        continuation.yield([grokKey.storageKey: usageSample(input: 1_500)])
        await waitUntil({ model.rows.first?.usage != nil })

        XCTAssertEqual(
            model.rows.first?.usage?.kind, .tokens,
            "Grok's tokens are its only honest data")
        XCTAssertEqual(model.rows.first?.usage?.metrics.first?.value, "1.5k in · 0 out")
        model.stop()
        continuation.finish()
    }

    func testAutoWithoutDataForAProviderWithoutQuotaShowsNoSection() async throws {
        let deepSeekKey = SessionKey(provider: "deepseek", providerSessionID: "d2")
        let (model, continuation) = await hoverModel(keys: [deepSeekKey])
        await waitUntil({ !model.rows.isEmpty })

        XCTAssertNil(model.rows.first?.usage)
        model.stop()
        continuation.finish()
    }

    func testSessionProviderIDsNameTheProvidersOnScreen() async {
        let grokKey = SessionKey(provider: "grok", providerSessionID: "g2")
        let (model, continuation) = await hoverModel(keys: [key, grokKey])
        await waitUntil({ model.rows.count == 2 })

        XCTAssertEqual(model.sessionProviderIDs, ["claude-code", "grok"])
        model.stop()
        continuation.finish()
    }

    /// Performance guard: one projection reads the newest quota once per
    /// provider, however many rows that provider has. Two Claude rows and one
    /// Codex row must cause as many Claude reads as Codex reads.
    func testNewestQuotaIsReadOncePerProviderPerProjection() async throws {
        final class Calls { var byProvider: [String: Int] = [:] }
        let calls = Calls()
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 20, windowMinutes: 300, resetsAt: base.addingTimeInterval(3_600)))
        let secondClaude = SessionKey(provider: "claude-code", providerSessionID: "s2")
        let codexKey = SessionKey(provider: "codex", providerSessionID: "c-once")
        let (model, continuation) = await hoverModel(
            keys: [key, secondClaude, codexKey],
            accountQuota: { providerID in
                calls.byProvider[providerID, default: 0] += 1
                return ([window], self.base.addingTimeInterval(-60))
            })
        await waitUntil({ model.rows.count == 3 && model.rows.allSatisfy { $0.usage != nil } })

        let claudeReads = calls.byProvider["claude-code"] ?? 0
        XCTAssertGreaterThan(claudeReads, 0)
        XCTAssertEqual(
            claudeReads, calls.byProvider["codex"] ?? 0,
            "a second row of the same provider must not read again")
        XCTAssertEqual(
            model.rows.compactMap { $0.usage?.metrics.first?.value },
            ["80 % übrig", "80 % übrig", "80 % übrig"])
        model.stop()
        continuation.finish()
    }

    /// API mode shows tokens only, so it never reads the quota at all.
    func testAPIModeNeverReadsTheQuota() async {
        final class Calls { var count = 0 }
        let calls = Calls()
        let (model, continuation) = await hoverModel(
            keys: [key], mode: .api,
            accountQuota: { _ in
                calls.count += 1
                return nil
            })
        continuation.yield([key.storageKey: usageSample(input: 1_500)])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens })

        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["1.5k in · 0 out"])
        XCTAssertEqual(calls.count, 0)
        model.stop()
        continuation.finish()
    }

    /// Task 4: when AccountsModel reports signed out or API/no-limit mode,
    /// hover cards never leak stale `claude-code.json` or pre-login sample
    /// windows and fall back to session tokens in `.auto` mode.
    func testSignedOutAndNoLimitGatesSuppressStaleQuotaAndFallBackToTokens() async throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 25, windowMinutes: 300, resetsAt: base.addingTimeInterval(3_600)))
        for gate: AccountHoverQuotaGate in [.signedOut, .suppressSubscriptionUseTokens] {
            let (model, continuation) = await hoverModel(
                keys: [key], mode: .auto,
                accountQuota: { _ in ([window], self.base.addingTimeInterval(-30)) },
                accountQuotaPolicy: { _ in gate })
            continuation.yield([
                key.storageKey: usageSample(
                    input: 1_800, derived: .subscription, windows: [window],
                    quotaObservedAt: base.addingTimeInterval(-30), observedAt: base)
            ])
            await waitUntil({ model.rows.first?.usage?.kind == .tokens })

            XCTAssertEqual(model.rows.first?.usage?.kind, .tokens, "\(gate)")
            XCTAssertEqual(
                model.rows.first?.usage?.metrics.map(\.value), ["1.8k in · 0 out"], "\(gate)")
            model.stop()
            continuation.finish()
        }
    }

    /// Task 4: after an account switch (`observedAfter`), pre-login windows
    /// from the sample or account store are blocked and `.auto` falls back to tokens.
    func testObservedAfterGateRejectsPreLoginWindowsAndAllowsPostLoginWindows() async throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: base.addingTimeInterval(3_600)))
        let loginTime = base.addingTimeInterval(-120)
        let (model, continuation) = await hoverModel(
            keys: [key], mode: .auto,
            accountQuota: { _ in ([window], loginTime.addingTimeInterval(-60)) },
            accountQuotaPolicy: { _ in .allowSubscription(observedAfter: loginTime) })
        continuation.yield([
            key.storageKey: usageSample(
                input: 2_500, derived: .subscription, windows: [window],
                quotaObservedAt: loginTime.addingTimeInterval(-10), observedAt: base)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .tokens })
        XCTAssertEqual(model.rows.first?.usage?.kind, .tokens)

        continuation.yield([
            key.storageKey: usageSample(
                input: 2_500, derived: .subscription, windows: [window],
                quotaObservedAt: loginTime.addingTimeInterval(30), observedAt: base)
        ])
        await waitUntil({ model.rows.first?.usage?.kind == .subscription })
        XCTAssertEqual(model.rows.first?.usage?.metrics.map(\.value), ["70 % übrig"])
        model.stop()
        continuation.finish()
    }

    /// Task 4: Grok's `rateLimitedAt` shows on the hover card even when token
    /// totals are still 0 on a rate-limited first turn.
    func testGrokRateLimitShowsOnHoverCardEvenWithZeroTokens() async throws {
        let grokKey = SessionKey(provider: "grok", providerSessionID: "g-limit")
        let (model, continuation) = await hoverModel(keys: [grokKey], mode: .auto)
        let sample = SessionUsageSample(
            totalsByModel: [:], scope: .providerSessionTotal, observedAt: base,
            rateLimitedAt: base.addingTimeInterval(-60))
        continuation.yield([grokKey.storageKey: sample])
        await waitUntil({ model.rows.first?.usage != nil })

        let usage = try XCTUnwrap(model.rows.first?.usage)
        XCTAssertEqual(usage.kind, .tokens)
        XCTAssertEqual(usage.metrics.map(\.label), ["Rate-Limit"])
        XCTAssertEqual(usage.metrics.map(\.value), ["Erreicht"])
        model.stop()
        continuation.finish()
    }

    /// Task 4: `mergeUsageSamples` notifies `usageSamplesObserver` immediately
    /// so AccountsModel updates Grok live facts without waiting 75 s.
    func testUsageSamplesObserverFiresImmediatelyOnMergeUsageSamples() async {
        let grokKey = SessionKey(provider: "grok", providerSessionID: "g-notify")
        let (model, continuation) = await hoverModel(keys: [grokKey], mode: .auto)
        var notifications = 0
        model.attachUsageSamplesObserver { notifications += 1 }

        continuation.yield([grokKey.storageKey: usageSample(input: 500)])
        await waitUntil({ notifications > 0 })
        XCTAssertEqual(notifications, 1)
        model.stop()
        continuation.finish()
    }
}
