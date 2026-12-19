import XCTest
@testable import UIModel
import DomainCore

final class UsageOverviewPresenterTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    /// The metrics the overview shows for a provider reading observed now.
    private func metrics(_ reading: AccountQuotaReading) -> [UsageOverviewMetric] {
        let now = Date()
        return UsageOverviewPresenter.readingMetrics(reading, observedAt: now, timeZone: utc, now: now)
    }

    private func windowMetric(
        _ window: UsageWindow, observedAt: Date, now: Date
    ) throws -> UsageOverviewMetric {
        try XCTUnwrap(
            UsageOverviewPresenter.readingMetrics(
                .windows([window]), observedAt: observedAt, timeZone: utc, now: now
            ).first)
    }

    private func card(
        _ id: String, _ signIn: AccountSignInState, _ quota: AccountQuotaState,
        now: Date = Date()
    ) -> UsageOverviewCard? {
        UsageOverviewPresenter.content(
            accounts: [(UsageAccountCatalog.descriptor(id: id)!, signIn, quota)],
            timeZone: utc, now: now
        ).cards.first
    }

    /// Plan F5 (S-08): a key stored next to a signed-out client whose sign-in
    /// feeds the quota is never fetched, so the card names the sign-in, not
    /// "Wird abgerufen …". Every other not-yet-read quota still loads.
    func testAStoredKeyWithoutTheClientSignInAsksForTheSignIn() throws {
        let claude = try XCTUnwrap(card("claude", .keyStored, .notConnected))
        XCTAssertEqual(claude.note, "Für das Nutzungslimit bei Claude anmelden.")
        let codex = try XCTUnwrap(card("codex", .keyStored, .notConnected))
        XCTAssertEqual(codex.note, "Für das Nutzungslimit bei Codex anmelden.")
        XCTAssertEqual(card("claude", .signedIn(plan: "Pro"), .notConnected)?.note, "Wird abgerufen …")
        XCTAssertEqual(card("deepseek", .keyStored, .notConnected)?.note, "Wird abgerufen …")
    }

    /// Fresh and before the reset: the exact share with a full-strength bar.
    func testFreshWindowShowsExactValueAndLiveBar() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let metric = try windowMetric(window, observedAt: now.addingTimeInterval(-14 * 60), now: now)
        XCTAssertEqual(metric.value, "70 % übrig")
        XCTAssertEqual(metric.remainingFraction ?? -1, 0.7, accuracy: 0.0001)
        XCTAssertFalse(metric.isStale)
    }

    /// Stale (older than 15 min) and before the reset: same value, dimmed.
    func testStaleWindowKeepsItsValueAndIsDimmed() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)))
        let metric = try windowMetric(window, observedAt: now.addingTimeInterval(-16 * 60), now: now)
        XCTAssertEqual(metric.value, "70 % übrig")
        XCTAssertEqual(metric.remainingFraction ?? -1, 0.7, accuracy: 0.0001)
        XCTAssertTrue(metric.isStale)
        XCTAssertTrue(
            UsageOverviewPresenter.isStale(
                observedAt: now.addingTimeInterval(-UsageOverviewPresenter.staleAfter - 1), now: now))
        XCTAssertFalse(
            UsageOverviewPresenter.isStale(
                observedAt: now.addingTimeInterval(-UsageOverviewPresenter.staleAfter), now: now))
    }

    /// Past its reset the old share is wrong and the new one unknown: an
    /// empty dimmed bar, "Unbekannt", never 100 % and never a missing bar.
    func testWindowPastItsResetShowsAnEmptyDimmedBar() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC
        let reset = now.addingTimeInterval(-3_600)
        for used: Double in [0, 90, 100] {
            let window = try XCTUnwrap(
                UsageWindow(
                    validatedPercent: used, windowMinutes: 300, resetsAt: reset))
            let metric = try windowMetric(window, observedAt: now, now: now)
            XCTAssertEqual(metric.value, "Unbekannt", "used \(used)")
            XCTAssertEqual(metric.detail, "Neues Fenster seit 07:00, Stand folgt")
            XCTAssertEqual(metric.remainingFraction, 0, "the bar stays, empty")
            XCTAssertTrue(metric.isStale)
        }
    }

    /// A reset before today names the day, so the time is not ambiguous.
    func testResetOnAnEarlierDayNamesTheDay() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 40, windowMinutes: 300, resetsAt: now.addingTimeInterval(-26 * 3_600)))
        let metric = try windowMetric(window, observedAt: now, now: now)
        XCTAssertEqual(metric.detail, "Neues Fenster seit 14.01. um 06:00 Uhr, Stand folgt")
    }

    /// A fully used window reads "0 % übrig" over an empty bar and names
    /// the reset (owner decision 2026-10-06).
    func testExhaustedWindowWithFutureResetNamesTheReset() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 100, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let metric = try windowMetric(window, observedAt: now, now: now)
        XCTAssertEqual(metric.value, "0 % übrig")
        XCTAssertEqual(metric.detail, UsageValueFormatter.resetText(window.resetsAt, timeZone: utc))
        XCTAssertTrue(metric.detail?.hasPrefix("Zurücksetzung am") ?? false)
        XCTAssertEqual(metric.remainingFraction, 0)
        XCTAssertFalse(metric.isStale)
    }

    func testExhaustedWindowWithoutResetPointsToTheNextMessage() throws {
        let window = try XCTUnwrap(UsageWindow(validatedPercent: 100, windowMinutes: 10_080))
        let now = Date()
        let metric = try windowMetric(window, observedAt: now, now: now)
        XCTAssertEqual(metric.value, "0 % übrig")
        XCTAssertEqual(metric.detail, "Neuer Stand mit der nächsten Nachricht")
        XCTAssertEqual(metric.remainingFraction, 0)
    }

    /// Every window keeps a bar, whatever its age or reset.
    func testEveryWindowHasABar() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let windows = try [
            UsageWindow(validatedPercent: 0, windowMinutes: 300),
            UsageWindow(validatedPercent: 100, windowMinutes: 300, resetsAt: now.addingTimeInterval(60)),
            UsageWindow(validatedPercent: 50, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(-60)),
        ].map { try XCTUnwrap($0) }
        for age: TimeInterval in [0, 16 * 60, 17 * 3_600] {
            let shown = UsageOverviewPresenter.readingMetrics(
                .windows(windows), observedAt: now.addingTimeInterval(-age), timeZone: utc, now: now)
            XCTAssertEqual(shown.count, 3)
            XCTAssertTrue(shown.allSatisfy { $0.remainingFraction != nil }, "age \(age) s")
            XCTAssertEqual(shown[2].value, "Unbekannt", "never the old share or 100 %")
        }
    }

    /// The 17-hour fixture: Claude data from 17 h ago, the 5-hour window
    /// reset since, the weekly window still running.
    func testSeventeenHourOldSnapshotDimsBothWindowsAndExplainsWhy() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let observed = now.addingTimeInterval(-17 * 3_600)
        let fiveHour = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 64, windowMinutes: 300, resetsAt: observed.addingTimeInterval(2 * 3_600)))
        let weekly = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 41, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(3 * 86_400)))
        let shown = try XCTUnwrap(
            card(
                "claude", .signedIn(plan: "Max"),
                .current(.windows([fiveHour, weekly]), observedAt: observed), now: now))
        XCTAssertEqual(shown.metrics.map(\.value), ["Unbekannt", "59 % übrig"])
        XCTAssertEqual(shown.metrics[0].detail, "Neues Fenster seit 14.01. um 17:00 Uhr, Stand folgt")
        XCTAssertEqual(shown.metrics.map(\.remainingFraction), [0, 0.59])
        XCTAssertTrue(shown.metrics.allSatisfy(\.isStale))
        XCTAssertEqual(shown.ageText, "Stand: 14.01. um 15:00 Uhr")
        XCTAssertEqual(shown.note, UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
    }

    func testStaleHintWordingPerSource() {
        XCTAssertEqual(
            UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine),
            "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Claude erneut.")
        // Neither a session nor a terminal is needed: Claude Code answers
        // `get_usage` without one (2026-10-08). The hint must never say so.
        for source in [UsageAccountQuotaSource.claudeStatusLine, .codexRollout] {
            let hint = UsageOverviewPresenter.staleSubscriptionHint(for: source) ?? ""
            XCTAssertFalse(hint.contains("Session"), hint)
            XCTAssertFalse(hint.contains("Terminal"), hint)
        }
        XCTAssertEqual(
            UsageOverviewPresenter.staleSubscriptionHint(for: .codexRollout),
            "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Codex erneut.")
        XCTAssertNil(UsageOverviewPresenter.staleSubscriptionHint(for: .deepSeekBalance))
    }

    /// A fresh subscription card has no hint; a stale Codex card has its own.
    func testStaleHintOnlyWhenStale() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        XCTAssertNil(
            card(
                "codex", .signedIn(plan: nil),
                .current(.windows([window]), observedAt: now), now: now)?.note)
        XCTAssertEqual(
            card(
                "codex", .signedIn(plan: nil),
                .current(.windows([window]), observedAt: now.addingTimeInterval(-3_600)),
                now: now)?.note,
            "Älterer Stand. „Aktualisieren“ in der Nutzungsübersicht fragt Codex erneut.")
    }

    func testExhaustedBalanceShowsZeroAndCreditAnEmptyBar() {
        let balance = metrics(.balance([AccountMoney(amount: 0, currency: "CNY")!]))
        XCTAssertEqual(balance.map(\.value), ["0,00\u{00A0}CNY"])
        XCTAssertNil(balance.first?.detail)
        XCTAssertNil(balance.first?.remainingFraction, "a balance is no share")

        let credit = metrics(
            .creditLimit(
                limit: 20, remaining: 0, used: 20, currency: "USD",
                resetPeriod: nil))
        XCTAssertEqual(credit.first?.value, "0,00\u{00A0}USD von 20,00\u{00A0}USD übrig")
        XCTAssertEqual(credit.first?.remainingFraction, 0)
        XCTAssertFalse(credit.first?.detail?.contains("Zurücksetzung") ?? false)
    }

    func testMixedCurrencyBalanceShowsOnlyFundedCurrencies() {
        let mixed = metrics(
            .balance([
                AccountMoney(amount: 0, currency: "USD")!,
                AccountMoney(amount: 110, currency: "CNY")!,
            ]))
        XCTAssertEqual(mixed.map(\.value), ["110,00\u{00A0}CNY"])
        let empty = metrics(
            .balance([
                AccountMoney(amount: 0, currency: "USD")!,
                AccountMoney(amount: 0, currency: "CNY")!,
            ]))
        XCTAssertEqual(empty.map(\.value), ["0,00\u{00A0}USD"])
    }

    /// The display rounding decides: below 0.05 % left reads "0 % übrig"
    /// with an empty bar.
    func testExhaustionBoundaryFollowsDisplayRounding() throws {
        func value(_ used: Double) throws -> String {
            UsageValueFormatter.remainingText(
                try XCTUnwrap(
                    UsageWindow(validatedPercent: used, windowMinutes: 300)))
        }
        XCTAssertEqual(try value(99.9), "0,1 % übrig")
        XCTAssertEqual(try value(99.95), "0,1 % übrig")
        XCTAssertEqual(try value(99.96), "0 % übrig")
        XCTAssertEqual(try value(100), "0 % übrig")
        let now = Date()
        let boundary = try XCTUnwrap(UsageWindow(validatedPercent: 99.95, windowMinutes: 300))
        XCTAssertFalse(UsageValueFormatter.isExhausted(boundary))
        let metric = try windowMetric(boundary, observedAt: now, now: now)
        XCTAssertGreaterThan(try XCTUnwrap(metric.remainingFraction), 0)
        let nearlyFull = try XCTUnwrap(UsageWindow(validatedPercent: 99.96, windowMinutes: 300))
        XCTAssertEqual(try windowMetric(nearlyFull, observedAt: now, now: now).remainingFraction, 0)
    }

    /// The hover card shares the wording.
    func testHoverCardFormatterSharesTheExhaustedWording() throws {
        let full = try XCTUnwrap(UsageWindow(validatedPercent: 100, windowMinutes: 300))
        let part = try XCTUnwrap(UsageWindow(validatedPercent: 59, windowMinutes: 300))
        XCTAssertEqual(UsageValueFormatter.remainingText(full), "0 % übrig")
        XCTAssertEqual(UsageValueFormatter.quotaDetailText(full), "Neuer Stand mit der nächsten Nachricht")
        XCTAssertEqual(UsageValueFormatter.remainingText(part), "41 % übrig")
        XCTAssertNil(UsageValueFormatter.quotaDetailText(part))
    }

    /// An old value is shown with its age; a recent one without.
    func testCardNamesTheAgeOfAnOldValue() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "codex"))
        func card(observedAt: Date) -> UsageOverviewCard? {
            UsageOverviewPresenter.content(
                accounts: [
                    (
                        descriptor, .signedIn(plan: "ChatGPT"),
                        .current(.windows([window]), observedAt: observedAt)
                    )
                ],
                timeZone: utc, now: now
            ).cards.first
        }
        XCTAssertNil(card(observedAt: now.addingTimeInterval(-60))?.ageText)
        XCTAssertEqual(
            card(observedAt: now.addingTimeInterval(-2 * 3_600))?.ageText,
            "Stand: heute 06:00")
        XCTAssertEqual(
            card(observedAt: now.addingTimeInterval(-26 * 3_600))?.ageText,
            "Stand: 14.01. um 06:00 Uhr")
        XCTAssertEqual(card(observedAt: now)?.planText, "Konto: ChatGPT")
    }

    /// A Codex plan from its session logs reads as a plan; the sign-in mode
    /// keeps "Konto".
    func testCodexPlanReadsAsPlan() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let descriptor = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "codex"))
        func plan(_ label: String) -> String? {
            UsageOverviewPresenter.content(
                accounts: [(descriptor, .signedIn(plan: label), .noRecentValue)],
                timeZone: utc, now: now
            ).cards.first?.planText
        }
        XCTAssertEqual(plan("Pro"), "Plan: Pro")
        XCTAssertEqual(plan("ChatGPT"), "Konto: ChatGPT")
        XCTAssertEqual(plan("API-Schlüssel"), "Konto: API-Schlüssel")
    }

    /// ADR-021 decision 6: the overview shows the last reported value at any
    /// age, with its age, and never swaps it for "kein aktueller Wert". Past
    /// 15 minutes it is dimmed and the card says how it gets refreshed.
    func testOldReadingIsShownWithItsAgeAtAnyAge() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(4 * 86_400)))
        for age: TimeInterval in [16 * 60, 3 * 3_600, 3 * 86_400] {
            let shown = try XCTUnwrap(
                card(
                    "claude", .signedIn(plan: nil),
                    .current(.windows([window]), observedAt: now.addingTimeInterval(-age)), now: now))
            XCTAssertEqual(shown.metrics.first?.value, "90 % übrig", "age \(age) s")
            XCTAssertEqual(shown.metrics.first?.isStale, true, "age \(age) s")
            XCTAssertNotNil(shown.ageText, "age \(age) s")
            XCTAssertEqual(
                shown.note,
                UsageOverviewPresenter.staleSubscriptionHint(for: .claudeStatusLine))
        }
    }

    func testWindowPastItsResetInTheCardReadsAsUnknownNotReset() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 10, windowMinutes: 300, resetsAt: now.addingTimeInterval(-1)))
        let shown = try XCTUnwrap(
            card(
                "codex", .signedIn(plan: nil),
                .current(.windows([window]), observedAt: now), now: now))
        XCTAssertEqual(shown.metrics.first?.value, "Unbekannt")
        XCTAssertEqual(shown.metrics.first?.remainingFraction, 0)
    }

    func testOnlyAccountsThatAreNotConnectedAreHiddenAndCounted() {
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (UsageAccountCatalog.descriptor(id: "grok")!, .signedOut, .notConnected),
                (UsageAccountCatalog.descriptor(id: "codex")!, .checkFailed, .notConnected),
                (UsageAccountCatalog.descriptor(id: "kilo")!, .clientMissing, .notConnected),
            ]
        let content = UsageOverviewPresenter.content(accounts: accounts, timeZone: utc)
        // Plan F8: a failed check is not "signed out"; it keeps a card.
        XCTAssertEqual(content.cards.map(\.id), ["codex"])
        XCTAssertEqual(content.hiddenCount, 2)
        XCTAssertEqual(
            content.footerText,
            "Weitere Anbieter erscheinen hier, sobald du dort angemeldet bist.")
        XCTAssertEqual(content.linkTitle, "In den Einstellungen anmelden")
    }

    /// A failed sign-in check keeps a card without numbers (owner decision
    /// 2026-11-25), while an uncheckable CLI with no reading is hidden so the
    /// usage overview lists only signed-in accounts.
    func testAnUnverifiedSignInKeepsACardWithoutNumbers() {
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (UsageAccountCatalog.descriptor(id: "qwen")!, .notCheckable, .notConnected),
                (UsageAccountCatalog.descriptor(id: "codex")!, .checkFailed, .notConnected),
                (UsageAccountCatalog.descriptor(id: "grok")!, .checkFailed, .notConnected),
            ]
        let content = UsageOverviewPresenter.content(accounts: accounts, timeZone: utc)
        XCTAssertEqual(content.hiddenCount, 1)
        XCTAssertEqual(content.inaccessibleCount, 0)
        XCTAssertNil(content.cards.first { $0.id == "qwen" })
        let codex = content.cards.first { $0.id == "codex" }
        XCTAssertEqual(codex?.note, "Anmeldung konnte nicht geprüft werden.")
        XCTAssertEqual(codex?.metrics, [])
        XCTAssertNil(codex?.planText)
        let grok = content.cards.first { $0.id == "grok" }
        XCTAssertEqual(
            grok?.note,
            "Anmeldung konnte nicht geprüft werden. Der Anbieter stellt kein Kontingent bereit.")
        XCTAssertEqual(grok?.metrics, [])
    }

    /// Plan P2: after a rebuild the Keychain may not hand a stored key over
    /// without asking. The account keeps a card that says so, shows no
    /// number from before, is not counted as signed out, and the footer
    /// points to the authorization instead of asking for a sign-in.
    func testAKeyInaccessibleAccountKeepsACardAndTheFooterAsksForAuthorization() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (
                    UsageAccountCatalog.descriptor(id: "openrouter")!, .keyInaccessible,
                    .current(
                        .creditLimit(
                            limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                            resetPeriod: .monthly), observedAt: now)
                )
            ]
        let content = UsageOverviewPresenter.content(
            accounts: accounts,
            consumption: [:],
            organization: ["openrouter": .inaccessible],
            timeZone: utc, now: now)
        XCTAssertEqual(content.cards.map(\.id), ["openrouter"], "the account does not vanish")
        let card = try XCTUnwrap(content.cards.first)
        XCTAssertEqual(
            card.note,
            "Zugriff nicht erlaubt. In den Einstellungen „Zugriff erlauben …“ wählen.")
        XCTAssertTrue(card.metrics.isEmpty, "no number it could not read")
        XCTAssertNil(card.planText)
        XCTAssertNil(card.ageText)
        XCTAssertEqual(content.hiddenCount, 0, "not counted as signed out")
        XCTAssertEqual(content.inaccessibleCount, 1)
        XCTAssertNil(content.emptyText)
        XCTAssertEqual(
            content.footerText,
            "AISM darf gespeicherte Schlüssel erst lesen, wenn du den Zugriff erlaubst.")
        XCTAssertFalse(content.footerText?.contains("anmelden") == true)
        XCTAssertFalse(content.footerText?.contains("angemeldet") == true)
        XCTAssertEqual(content.linkTitle, "In den Einstellungen erlauben")
    }

    /// With a signed-out account beside it, the footer asks for that sign-in
    /// and still names the authorization; the link opens the settings, which
    /// hold both actions.
    func testTheFooterKeepsSignInAndAuthorizationApart() {
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (UsageAccountCatalog.descriptor(id: "deepseek")!, .keyInaccessible, .notConnected),
                (UsageAccountCatalog.descriptor(id: "codex")!, .signedOut, .notConnected),
            ]
        let content = UsageOverviewPresenter.content(accounts: accounts, timeZone: utc)
        XCTAssertEqual(content.cards.map(\.id), ["deepseek"])
        XCTAssertEqual(content.hiddenCount, 1)
        XCTAssertEqual(
            content.footerText,
            "AISM darf gespeicherte Schlüssel erst lesen, wenn du den Zugriff erlaubst. "
                + "Weitere Anbieter erscheinen hier, sobald du dort angemeldet bist.")
        XCTAssertEqual(content.linkTitle, "In den Einstellungen erlauben")
    }

    /// A check without an answer takes neither the last value nor the
    /// organization figure, and the card says the sign-in is unchecked.
    func testAFailedCheckKeepsTheOrganizationFigure() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let spend = AccountQuotaReading.organizationSpend(
            amount: try XCTUnwrap(AccountMoney(amount: 20, currency: "USD")),
            from: now.addingTimeInterval(-86_400), to: now)
        let content = UsageOverviewPresenter.content(
            accounts: [(UsageAccountCatalog.descriptor(id: "cursor")!, .checkFailed, .notConnected)],
            organization: ["cursor": .current(spend, observedAt: now)], timeZone: utc, now: now)
        XCTAssertEqual(content.cards.count, 1)
        XCTAssertFalse(content.cards[0].metrics.isEmpty)
        XCTAssertNotNil(content.cards[0].note)
    }

    /// Flipped deliberately (2026-10-02): a connected account without a
    /// documented quota used to be hidden, which read as signed out. ADR-021 §5
    /// says it shows that the provider gives no quota.
    func testConnectedAccountsWithoutADocumentedQuotaShowACardAndNoFooterAsk() throws {
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (UsageAccountCatalog.descriptor(id: "mimo")!, .credentialFound, .notProvided),
                (UsageAccountCatalog.descriptor(id: "mistral")!, .keyStored, .notProvided),
            ]
        let content = UsageOverviewPresenter.content(accounts: accounts, timeZone: utc)
        XCTAssertEqual(content.cards.map(\.id), ["mimo", "mistral"])
        XCTAssertEqual(content.hiddenCount, 0)
        XCTAssertNil(content.footerText)
        XCTAssertNil(content.emptyText)
        XCTAssertEqual(
            content.cards[0].note,
            "Angemeldet (lokal erkannt). Der Anbieter stellt kein Kontingent bereit.")
        XCTAssertEqual(
            content.cards[1].note,
            "API-Schlüssel gespeichert, nicht geprüft. Der Anbieter stellt kein Kontingent bereit.")
        XCTAssertTrue(content.cards.allSatisfy { $0.metrics.isEmpty })
        XCTAssertFalse(content.cards.contains { $0.note?.contains("übrig") == true })
    }

    /// Plan F4 (S-05): Anthropic provides subscription limits, so a Claude
    /// sign-in without one says so for this sign-in instead of claiming the
    /// provider has none. Every other quota-less account keeps its text.
    func testClaudeWithoutASubscriptionLimitNamesThisSignIn() throws {
        let note = try XCTUnwrap(card("claude", .signedIn(plan: nil), .notProvided)?.note)
        XCTAssertTrue(
            note.hasSuffix(" Claude Code meldet für diese Anmeldung kein Abo-Limit."), note)
        XCTAssertFalse(note.contains("Der Anbieter stellt kein Kontingent bereit."), note)
        XCTAssertEqual(
            card("mimo", .credentialFound, .notProvided)?.note,
            "Angemeldet (lokal erkannt). Der Anbieter stellt kein Kontingent bereit.")
    }

    /// Operator request 2026-10-08: providers in use come first. Grok without
    /// a session sat above a DeepSeek card that shows a balance.
    func testCardsWithNumbersComeBeforeCardsWithoutAQuota() throws {
        let usd = AccountQuotaState.current(
            .balance([AccountMoney(amount: 9.63, currency: "USD")!]), observedAt: Date())
        let grok = UsageAccountCatalog.descriptor(id: "grok")!
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (grok, .credentialFound, .notProvided),
                (UsageAccountCatalog.descriptor(id: "mimo")!, .credentialFound, .notProvided),
                (UsageAccountCatalog.descriptor(id: "deepseek")!, .keyStored, usd),
                (UsageAccountCatalog.descriptor(id: "kimi")!, .keyStored, .loading),
            ]
        XCTAssertEqual(
            UsageOverviewPresenter.content(accounts: accounts, timeZone: utc)
                .cards.map(\.id), ["deepseek", "kimi", "grok", "mimo"])

        // A running Grok session gives Grok numbers, so it moves back up.
        let facts = UsageProviderFacts(rateLimitedAt: Date())
        XCTAssertEqual(
            UsageOverviewPresenter.content(
                accounts: accounts, providerFacts: ["grok": facts], timeZone: utc
            )
            .cards.map(\.id), ["grok", "deepseek", "kimi", "mimo"])
    }

    func testGrokWithoutLiveSessionSaysWhenNumbersAppear() throws {
        let grok = UsageAccountCatalog.descriptor(id: "grok")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. No facts and no organization account: names /usage, local facts, and xAI org option.
        let plain = UsageOverviewPresenter.content(
            accounts: [(grok, .credentialFound, .notProvided)], providerFacts: [:], timeZone: utc)
        let plainNote = try XCTUnwrap(plain.cards.first?.note)
        XCTAssertTrue(plainNote.contains("/usage"))
        XCTAssertTrue(plainNote.contains("lokale Verbrauchswerte"))
        XCTAssertTrue(plainNote.contains("Organisationskonto verbinden"))

        // 2. Local session facts present: concise /usage note beside metrics, no org prompt.
        let withFacts = UsageOverviewPresenter.content(
            accounts: [(grok, .credentialFound, .notProvided)],
            providerFacts: ["grok": UsageProviderFacts(rateLimitedAt: now)],
            timeZone: utc, now: now)
        let factsNote = try XCTUnwrap(withFacts.cards.first?.note)
        XCTAssertTrue(factsNote.contains("/usage"))
        XCTAssertFalse(factsNote.contains("Organisationskonto verbinden"))

        // 3. xAI organization already connected: retains /usage and omits org prompt.
        let orgReading = AccountQuotaReading.organizationPrepaidBalance(
            AccountMoney(amount: 42, currency: "USD")!)
        let withOrg = UsageOverviewPresenter.content(
            accounts: [(grok, .credentialFound, .notProvided)],
            organization: ["grok": .current(orgReading, observedAt: now)],
            timeZone: utc, now: now)
        let orgNote = try XCTUnwrap(withOrg.cards.first?.note)
        XCTAssertTrue(orgNote.contains("/usage"))
        XCTAssertFalse(orgNote.contains("Organisationskonto verbinden"))
    }

    func testConnectedAccountBeforeItsQuotaIsReadReadsAsLoadingNotHidden() throws {
        let claude = UsageAccountCatalog.descriptor(id: "claude")!
        let content = UsageOverviewPresenter.content(
            accounts: [(claude, .signedIn(plan: nil), .notConnected)], timeZone: utc)
        XCTAssertEqual(try XCTUnwrap(content.cards.first).note, "Wird abgerufen …")
        XCTAssertEqual(content.hiddenCount, 0)
    }

    func testStatusNotesNeverPretendToBeValues() throws {
        let kimi = try XCTUnwrap(card("kimi", .keyStored, .unauthorized))
        XCTAssertEqual(kimi.note, "Schlüssel abgelehnt. In den Einstellungen erneuern.")
        XCTAssertTrue(kimi.metrics.isEmpty)
        XCTAssertEqual(
            try XCTUnwrap(card("deepseek", .keyStored, .unavailable)).note,
            "Kontingent derzeit nicht verfügbar.")
        XCTAssertEqual(
            try XCTUnwrap(card("kimi", .keyStored, .failed)).note,
            "Abruf fehlgeschlagen. Wird beim nächsten Öffnen erneut versucht.")
        XCTAssertEqual(
            try XCTUnwrap(card("openrouter", .keyStored, .loading)).note,
            "Wird abgerufen …")
        let stale = try XCTUnwrap(card("claude", .signedIn(plan: nil), .noRecentValue))
        XCTAssertEqual(
            stale.note, "Gerade kein aktueller Wert. Noch kein Limit von Claude. „Aktualisieren“ in der Nutzungsübersicht fragt Claude.")
        XCTAssertTrue(stale.metrics.allSatisfy { $0.remainingFraction == nil })
    }

    /// Codex is asked directly (ADR-021, 2026-10-07): without a value the
    /// card says Codex has reported none yet and names where "Aktualisieren"
    /// asks; it never claims a failed read (the hover card shares the text
    /// and never refreshes) and never that a session or a first use is needed.
    func testCodexWithoutAValueSaysCodexReportedNone() throws {
        let codex = try XCTUnwrap(card("codex", .signedIn(plan: "ChatGPT"), .noRecentValue))
        XCTAssertEqual(
            codex.note,
            "Gerade kein aktueller Wert. Noch kein Limit von Codex."
                + " „Aktualisieren“ in der Nutzungsübersicht fragt Codex.")
        XCTAssertFalse(codex.note?.contains("Session") ?? true)
        XCTAssertFalse(codex.note?.contains("ersten Nutzung") ?? true)
        XCTAssertFalse(codex.note?.contains("gerade keinen") ?? true, "no claim of a failed read")
        let window = try XCTUnwrap(UsageWindow(validatedPercent: 12, windowMinutes: 300))
        let live = try XCTUnwrap(
            card(
                "codex", .signedIn(plan: "ChatGPT"),
                .current(.windows([window]), observedAt: Date())))
        XCTAssertNil(live.note, "a live answer needs no note")
    }

    func testWindowsShowRemainingUsedResetAndBar() throws {
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 38, windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 1_800_000_000)))
        let now = Date(timeIntervalSince1970: 1_799_990_000)
        let shown = try XCTUnwrap(
            card(
                "claude", .signedIn(plan: "Max"),
                .current(.windows([window]), observedAt: now), now: now))
        XCTAssertEqual(shown.planText, "Plan: Max")
        let metric = try XCTUnwrap(shown.metrics.first)
        XCTAssertEqual(metric.label, "5-Stunden-Limit")
        XCTAssertEqual(metric.value, "62 % übrig")
        XCTAssertEqual(metric.remainingFraction ?? -1, 0.62, accuracy: 0.0001)
        XCTAssertEqual(metric.detail, "Zurücksetzung am\u{00A0}15.01. um\u{00A0}08:00\u{00A0}Uhr")
    }

    func testCreditLimitAndUnlimitedKey() {
        let limited = metrics(
            .creditLimit(
                limit: 20, remaining: 7.15, used: 12.85, currency: "USD",
                resetPeriod: .monthly))
        XCTAssertEqual(limited.first?.label, "Limit monatlich")
        XCTAssertEqual(limited.first?.value, "7,15\u{00A0}USD von 20,00\u{00A0}USD übrig")
        XCTAssertEqual(limited.first?.detail, "12,85\u{00A0}USD genutzt")
        XCTAssertEqual(limited.first?.remainingFraction ?? -1, 0.3575, accuracy: 0.0001)

        let unlimited = metrics(
            .creditLimit(
                limit: nil, remaining: nil, used: 1234.5, currency: "USD",
                resetPeriod: nil))
        XCTAssertEqual(unlimited.first?.value, "1.234,50\u{00A0}USD")
        XCTAssertEqual(unlimited.first?.detail, "Kein Limit gesetzt")
        XCTAssertNil(unlimited.first?.remainingFraction)

        let periodOnly = metrics(
            .creditLimit(
                limit: 10, remaining: 4, used: nil, currency: "USD",
                resetPeriod: .monthly))
        XCTAssertNil(periodOnly.first?.detail)
        XCTAssertEqual(periodOnly.first?.value, "4,00\u{00A0}USD von 10,00\u{00A0}USD übrig")
    }

    /// ADR-021 amendment (P4): organization figures are whole-organization
    /// amounts as reported, labelled as such, with the asked period, and
    /// never a bar.
    func testOrganizationSpendNamesProviderPeriodAndScope() {
        let from = Date(timeIntervalSince1970: 1_798_761_600)  // 2027-01-01T00:00:00Z
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15T08:00:00Z
        let reading = AccountQuotaReading.organizationSpend(
            amount: AccountMoney(amount: 1234.5, currency: "USD")!, from: from, to: now)
        let zone = TimeZone(identifier: "Europe/Berlin")!
        let today = UsageOverviewPresenter.organizationMetrics(
            reading, provider: "Anthropic", timeZone: zone, now: now)
        XCTAssertEqual(today.map(\.label), ["Organisation (API)"])
        XCTAssertEqual(today.first?.value, "1.234,50\u{00A0}USD")
        XCTAssertEqual(today.first?.detail, "Kosten laut Anthropic, 01.01. bis heute, gesamte Organisation")
        XCTAssertNil(today.first?.remainingFraction)

        let later = UsageOverviewPresenter.organizationMetrics(
            reading, provider: "OpenAI", timeZone: zone, now: now.addingTimeInterval(86_400))
        XCTAssertEqual(later.first?.detail, "Kosten laut OpenAI, 01.01. bis 15.01., gesamte Organisation")

        let unnamed = UsageOverviewPresenter.readingMetrics(reading, observedAt: now, timeZone: zone, now: now)
        XCTAssertEqual(unnamed.first?.detail, "Kosten, 01.01. bis heute, gesamte Organisation")
    }

    /// A current organization reading joins the card under the default
    /// method's metrics, with the provider named and its own age; the card
    /// then counts as one with numbers. A rejected or loading reading adds
    /// nothing and leaves the default note alone.
    func testOrganizationReadingJoinsTheCardBelowTheDefaultMethod() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let grok = UsageAccountCatalog.descriptor(id: "grok")!
        let claude = UsageAccountCatalog.descriptor(id: "claude")!
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 30, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let accounts:
            [(
                descriptor: UsageAccountDescriptor, signIn: AccountSignInState,
                quota: AccountQuotaState
            )] = [
                (grok, .credentialFound, .notProvided),
                (UsageAccountCatalog.descriptor(id: "mimo")!, .credentialFound, .notProvided),
                (claude, .signedIn(plan: "Max"), .current(.windows([window]), observedAt: now)),
            ]
        let balance = AccountQuotaReading.organizationPrepaidBalance(
            AccountMoney(amount: 10.5, currency: "USD")!)
        let spend = AccountQuotaReading.organizationSpend(
            amount: AccountMoney(amount: 3, currency: "USD")!,
            from: Date(timeIntervalSince1970: 1_798_761_600), to: now)
        let content = UsageOverviewPresenter.content(
            accounts: accounts,
            organization: [
                "grok": .current(balance, observedAt: now.addingTimeInterval(-10 * 60)),
                "claude": .current(spend, observedAt: now),
            ],
            timeZone: utc, now: now)
        XCTAssertEqual(
            content.cards.map(\.id), ["grok", "claude", "mimo"],
            "an organization figure moves Grok out of the quotaless tail, catalog order kept")
        let grokCard = try XCTUnwrap(content.cards.first { $0.id == "grok" })
        XCTAssertEqual(grokCard.metrics.map(\.label), ["Organisation (API)"])
        XCTAssertEqual(grokCard.metrics.first?.value, "10,50\u{00A0}USD")
        XCTAssertEqual(
            grokCard.metrics.first?.detail,
            "Prepaid-Guthaben laut xAI, gesamtes Team, Stand: heute 07:50")
        let claudeCard = try XCTUnwrap(content.cards.first { $0.id == "claude" })
        XCTAssertEqual(
            claudeCard.metrics.last?.label, "Organisation (API)",
            "the organization group comes after the user's own metrics")
        XCTAssertEqual(
            claudeCard.metrics.last?.detail,
            "Kosten laut Anthropic, 01.01. bis heute, gesamte Organisation")
        XCTAssertGreaterThan(claudeCard.metrics.count, 1)

        for state in [AccountOrganizationState.loading, .unauthorized, .forbidden, .failed] {
            let rejected = UsageOverviewPresenter.content(
                accounts: accounts, organization: ["grok": state], timeZone: utc, now: now)
            XCTAssertEqual(rejected.cards.map(\.id), ["claude", "grok", "mimo"], "\(state)")
            let card = try XCTUnwrap(rejected.cards.first { $0.id == "grok" })
            XCTAssertTrue(card.metrics.isEmpty, "\(state)")
            XCTAssertEqual(
                card.note,
                "Angemeldet (lokal erkannt). "
                    + UsageOverviewPresenter.grokQuotaNote(hasFacts: false, hasOrganization: false),
                "\(state)")
        }
    }

    func testOrganizationCreditsShowPurchasedUsedAndDifference() {
        let reading = AccountQuotaReading.organizationCredits(
            purchased: AccountMoney(amount: 50, currency: "USD")!,
            used: AccountMoney(amount: 12.25, currency: "USD")!)
        let metrics = UsageOverviewPresenter.organizationMetrics(
            reading, provider: "OpenRouter", timeZone: .current)
        XCTAssertEqual(metrics.map(\.label), ["Guthaben gekauft", "Guthaben genutzt", "Differenz"])
        XCTAssertEqual(metrics.map(\.value), ["50,00\u{00A0}USD", "12,25\u{00A0}USD", "37,75\u{00A0}USD"])
        XCTAssertEqual(metrics[0].detail, "laut OpenRouter, gesamtes Konto")
        XCTAssertEqual(metrics[2].detail, "Gekauft minus genutzt")
        XCTAssertTrue(metrics.allSatisfy { $0.remainingFraction == nil })
    }

    func testOrganizationPrepaidBalanceIsLabelledAsTheTeamsPrepaidBalance() {
        let metrics = UsageOverviewPresenter.organizationMetrics(
            .organizationPrepaidBalance(AccountMoney(amount: 10.5, currency: "USD")!),
            provider: "xAI", timeZone: .current)
        XCTAssertEqual(metrics.map(\.label), ["Organisation (API)"])
        XCTAssertEqual(metrics.first?.value, "10,50\u{00A0}USD")
        XCTAssertEqual(metrics.first?.detail, "Prepaid-Guthaben laut xAI, gesamtes Team")
        XCTAssertNil(metrics.first?.remainingFraction)
    }

    func testBalanceHasNoBar() {
        let result = metrics(.balance([AccountMoney(amount: 110, currency: "CNY")!]))
        XCTAssertEqual(result.map(\.value), ["110,00\u{00A0}CNY"])
        XCTAssertNil(result.first?.remainingFraction)
    }

    func testUsagePresentationModeHasItsOwnFixedSize() {
        XCTAssertEqual(
            PanelPresentationPolicy.size(
                for: .usage, sessionCount: 3, availableWidth: 1_000,
                availableHeight: .greatestFiniteMagnitude),
            UsageOverviewLayout.size)
        XCTAssertTrue(PanelPresentationPolicy.showsUsage(.compact))
        XCTAssertFalse(PanelPresentationPolicy.showsUsage(.usage))
        XCTAssertFalse(PanelHoverPolicy.showsHoverCards(.usage))
    }

    /// P7b: an inaccessible API key or organization slot increments
    /// `inaccessibleCount` even when the CLI sign-in is connected.
    func testP7bInaccessibleSecretBesideConnectedCLICountsInFooter() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let codex = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "codex"))
        let content = UsageOverviewPresenter.content(
            entries: [
                UsageOverviewAccountInput(
                    id: "claude", displayName: "Claude", descriptor: claude,
                    signIn: .signedIn(plan: "Pro"), quota: .noRecentValue,
                    hasInaccessibleKey: true),
                UsageOverviewAccountInput(
                    id: "codex", displayName: "Codex", descriptor: codex,
                    signIn: .signedIn(plan: "Plus"), quota: .noRecentValue,
                    hasInaccessibleKey: false),
            ],
            organization: ["codex": .inaccessible])
        XCTAssertEqual(content.inaccessibleCount, 2)
        XCTAssertNotNil(content.footerText)
    }

    /// P7b: a stored-only or un-handed-over key never claims `"Mit API-Schlüssel"`
    /// as its plan text; only `.verifiedBy` accounts do.
    func testP7bPlanTextIsHonestForStoredOnlyKey() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let openrouter = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "openrouter"))
        let content = UsageOverviewPresenter.content(
            entries: [
                UsageOverviewAccountInput(
                    id: "claude", displayName: "Claude", descriptor: claude,
                    signIn: .keyStored, quota: .notConnected),
                UsageOverviewAccountInput(
                    id: "openrouter", displayName: "OpenRouter", descriptor: openrouter,
                    signIn: .keyStored, quota: .loading),
            ])
        XCTAssertEqual(
            content.cards.first { $0.id == "claude" }?.planText,
            "API-Schlüssel gespeichert, nicht geprüft")
        XCTAssertEqual(
            content.cards.first { $0.id == "openrouter" }?.planText,
            "Mit API-Schlüssel")
    }

    /// P8b: multiple instances of one provider produce distinct cards with
    /// their instance id and display label.
    func testP8bMultiInstanceCardsKeepDistinctIDsAndDisplayNames() throws {
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let content = UsageOverviewPresenter.content(
            entries: [
                UsageOverviewAccountInput(
                    id: "claude", displayName: "Claude", descriptor: claude,
                    signIn: .signedIn(plan: "Pro"), quota: .noRecentValue),
                UsageOverviewAccountInput(
                    id: "claude@2", displayName: "Claude · Arbeit", descriptor: claude,
                    signIn: .signedIn(plan: "Max"), quota: .noRecentValue),
            ])
        XCTAssertEqual(content.cards.map(\.id), ["claude", "claude@2"])
        XCTAssertEqual(content.cards.map(\.name), ["Claude", "Claude · Arbeit"])
    }

    /// Task 1: Antigravity status-line windows surface on the card even though
    /// `agy` CLI sign-in is `.notCheckable`.
    func testAntigravityStatusLineWindowsSurfaceBesideUncheckableSignIn() throws {
        let agy = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "antigravity"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 20, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let content = UsageOverviewPresenter.content(
            entries: [
                UsageOverviewAccountInput(
                    id: "antigravity", displayName: "Antigravity", descriptor: agy,
                    signIn: .notCheckable,
                    quota: .current(.windows([window]), observedAt: now))
            ],
            timeZone: TimeZone(identifier: "UTC")!, now: now)
        let card = try XCTUnwrap(content.cards.first { $0.id == "antigravity" })
        XCTAssertEqual(card.metrics.map(\.value), ["80 % übrig"])
        XCTAssertEqual(card.note, "Anmeldung nicht prüfbar.")
    }

    /// Task 4: `UsageValueFormatter.rateLimitMetric` formats Grok rate limits.
    func testRateLimitMetricFormatting() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertNil(UsageValueFormatter.rateLimitMetric(limitedAt: nil, timeZone: utc, now: now))
        let fresh = try XCTUnwrap(
            UsageValueFormatter.rateLimitMetric(
                limitedAt: now.addingTimeInterval(-60), timeZone: utc, now: now))
        XCTAssertEqual(fresh.label, "Rate-Limit")
        XCTAssertEqual(fresh.value, "Erreicht")
        XCTAssertFalse(fresh.isStale)
        let stale = try XCTUnwrap(
            UsageValueFormatter.rateLimitMetric(
                limitedAt: now.addingTimeInterval(-7_200), timeZone: utc, now: now))
        XCTAssertEqual(stale.value, "Zuletzt erreicht")
        XCTAssertTrue(stale.detail?.hasPrefix("Stand ") == true)
        XCTAssertFalse(stale.isStale)
    }

    /// D-02: Muse `no_allowance` renders an honest, factual note with zero
    /// metrics instead of "Gerade kein aktueller Wert."
    func testMuseNotProvidedRendersHonestNoAllowanceNoteWithoutMetrics() throws {
        let muse = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "muse"))
        let content = UsageOverviewPresenter.content(
            accounts: [(muse, .credentialFound, .notProvided)], timeZone: utc)
        let card = try XCTUnwrap(content.cards.first { $0.id == "muse" })
        XCTAssertEqual(
            card.note, "Angemeldet (lokal erkannt). Muse meldet für dieses Konto kein Abo-Kontingent.")
        XCTAssertEqual(card.metrics, [])
    }

    /// Phase 3 (OpenCode Go): no-key state shows explicit hint with zero bars,
    /// weekly 100% `rate-limited` renders exhausted at 0% remaining, `403`
    /// renders key-scoped entitlement copy, and `404` `.failed` makes no
    /// subscription claim.
    func testOpenCodeGoPresenterCoversNoKeyExhaustedWeeklyForbiddenAndFailed() throws {
        let opencode = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "opencode"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. CLI signed in without API key: explicit hint, zero metrics.
        let noKey = UsageOverviewPresenter.content(
            accounts: [(opencode, .signedIn(plan: nil), .notConnected)], timeZone: utc, now: now)
        let noKeyCard = try XCTUnwrap(noKey.cards.first { $0.id == "opencode" })
        XCTAssertEqual(
            noKeyCard.note,
            "AISM zeigt noch kein OpenCode-Go-Kontingent an. Hinterlege deinen OpenCode-API-Schlüssel in den Einstellungen.")
        XCTAssertEqual(noKeyCard.metrics, [])

        // 2. Documented Go windows with weekly at 100% (rate-limited): 3 bars, weekly exhausted.
        let rolling = try XCTUnwrap(
            UsageWindow(validatedPercent: 1, windowMinutes: 300, resetsAt: now.addingTimeInterval(3_600)))
        let weekly = try XCTUnwrap(
            UsageWindow(
                validatedPercent: 100, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400)))
        let reading = AccountQuotaReading.goPlanWindows(
            rolling: rolling, weekly: weekly, monthlyUsedPercent: 44,
            monthlyResetsAt: now.addingTimeInterval(86_400 * 10))
        let live = UsageOverviewPresenter.content(
            accounts: [(opencode, .keyStored, .current(reading, observedAt: now))],
            timeZone: utc, now: now)
        let liveCard = try XCTUnwrap(live.cards.first { $0.id == "opencode" })
        XCTAssertEqual(liveCard.metrics.map(\.label), ["5-Stunden-Limit", "Wochenlimit", "Monatslimit"])
        XCTAssertEqual(liveCard.metrics[0].value, "99 % übrig")
        XCTAssertEqual(liveCard.metrics[1].value, "0 % übrig")
        XCTAssertEqual(liveCard.metrics[1].remainingFraction, 0)
        XCTAssertEqual(liveCard.metrics[2].value, "56 % übrig")

        // 3. 403 forbidden: key-scoped copy without guessing workspace subscription state.
        let forbidden = UsageOverviewPresenter.content(
            accounts: [(opencode, .keyStored, .forbidden)], timeZone: utc, now: now)
        XCTAssertEqual(
            try XCTUnwrap(forbidden.cards.first { $0.id == "opencode" }).note,
            "Mit diesem Schlüssel kannst du kein Go-Kontingent abrufen.")

        // 4. 404 / generic failed: makes no subscription claim.
        let failed = UsageOverviewPresenter.content(
            accounts: [(opencode, .keyStored, .failed)], timeZone: utc, now: now)
        let failedNote = try XCTUnwrap(failed.cards.first { $0.id == "opencode" }?.note)
        XCTAssertFalse(failedNote.contains("Go-Kontingent"))
        XCTAssertFalse(failedNote.contains("Abo"))
    }
}
