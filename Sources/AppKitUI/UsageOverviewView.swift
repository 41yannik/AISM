import SwiftUI
import AppCore
import DomainCore
import UIModel

/// The panel's usage overview: one card per signed-in provider that reports a
/// limit, its limits stacked below the name (operator design, 2026-10-01).
/// Everyone else is left out and summed up in the footer, which opens the
/// provider settings. Opened with the gauge in the rail header.
struct UsageOverviewView: View {
    @ObservedObject var accounts: AccountsModel
    let onCollapse: () -> Void
    let onSignInSettings: () -> Void
    let onClose: () -> Void
    /// "Keine neueren Daten" after a forced refresh that found nothing newer.
    @State private var showsNoNewerData = false
    /// The outcome sequence already present when this view appeared. The
    /// model keeps its last outcome, so without this a reopened overview
    /// would replay an old "Keine neueren Daten".
    @State private var sequenceAtAppear: Int

    /// How long the notice stays; shortened by the lifecycle test.
    private let noticeDuration: TimeInterval
    /// Test hook: called whenever the notice appears or disappears.
    private let onNoticeChange: ((Bool) -> Void)?

    init(
        accounts: AccountsModel, onCollapse: @escaping () -> Void,
        onSignInSettings: @escaping () -> Void, onClose: @escaping () -> Void,
        noticeDuration: TimeInterval = UsageOverviewView.noNewerDataDuration,
        onNoticeChange: ((Bool) -> Void)? = nil
    ) {
        self.accounts = accounts
        self.onCollapse = onCollapse
        self.onSignInSettings = onSignInSettings
        self.onClose = onClose
        self.noticeDuration = noticeDuration
        self.onNoticeChange = onNoticeChange
        _sequenceAtAppear = State(initialValue: Self.sequenceBaseline(accounts))
    }

    /// The outcome sequence a newly shown overview treats as already seen.
    @MainActor
    static func sequenceBaseline(_ accounts: AccountsModel) -> Int {
        accounts.forcedRefreshOutcome?.sequence ?? 0
    }

    /// Whether `outcome` earns the notice: a forced refresh that found
    /// nothing newer and that ran after the overview appeared.
    static func showsNoNewerDataNotice(
        _ outcome: AccountsModel.ForcedRefreshOutcome?, sequenceAtAppear: Int
    ) -> Bool {
        guard let outcome else { return false }
        return !outcome.foundNewerData && outcome.sequence > sequenceAtAppear
    }

    /// How long "Keine neueren Daten" stays visible.
    static let noNewerDataDuration: TimeInterval = 3

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            // The window is sized to this content (PanelController measures
            // `UsageOverviewBody`); the scroll view only matters once the
            // content outgrows the screen share in `UsageOverviewLayout`.
            ScrollView(.vertical, showsIndicators: false) {
                UsageOverviewBody(
                    content: content, onSignInSettings: onSignInSettings,
                    refreshNotice: showsNoNewerData
                        ? UsageOverviewContent.noNewerDataText : nil)
            }
        }
        .task(id: accounts.forcedRefreshOutcome?.sequence) {
            guard
                Self.showsNoNewerDataNotice(
                    accounts.forcedRefreshOutcome, sequenceAtAppear: sequenceAtAppear)
            else {
                showsNoNewerData = false
                return
            }
            showsNoNewerData = true
            try? await Task.sleep(nanoseconds: UInt64(max(0, noticeDuration) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            showsNoNewerData = false
        }
        .frame(width: UsageOverviewLayout.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PanelPalette.void.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.15), lineWidth: 1)
        }
        .preferredColorScheme(.dark)
        .onChange(of: showsNoNewerData) { _, shown in onNoticeChange?(shown) }
        .onAppear {
            // A view kept alive across close and reopen starts over too.
            sequenceAtAppear = Self.sequenceBaseline(accounts)
            showsNoNewerData = false
            accounts.surfaceDidOpen("usage.overview")
        }
        .onDisappear { accounts.surfaceDidClose("usage.overview") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accounts.refreshIfOpen()
        }
    }

    private var content: UsageOverviewContent {
        UsageOverviewContent.from(accounts.accounts)
    }

    private var header: some View {
        HStack(spacing: HorizontalPanelLayout.headerItemSpacing) {
            Image(systemName: UsageOverviewView.symbolName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(PanelPalette.secondaryText)
            Text("Nutzungslimits")
                .font(.system(size: HorizontalPanelLayout.headerTitleFontSize, weight: .medium))
                .foregroundStyle(PanelPalette.secondaryText)
            Spacer(minLength: HorizontalPanelLayout.headerItemSpacing)
            // The button stays in the hierarchy while a pass runs (recorded,
            // same slot); a small spinner covers it and it takes no clicks.
            PanelIconButton(
                systemImage: "arrow.clockwise", title: "Aktualisieren",
                id: "usage.refresh"
            ) { accounts.refresh(force: true) }
            .opacity(accounts.isRefreshing ? 0 : 1)
            .disabled(accounts.isRefreshing)
            .overlay {
                if accounts.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                        .frame(width: 16, height: 16)
                        .accessibilityLabel("Wird aktualisiert")
                }
            }
            PanelIconButton(
                systemImage: "arrow.down.right.and.arrow.up.left",
                title: "Kompakte Ansicht", id: "usage.collapse", action: onCollapse)
            PanelIconButton(
                systemImage: "gearshape", title: "Anbieter-Einstellungen",
                id: "usage.settings", action: onSignInSettings)
            PanelIconButton(
                systemImage: "xmark", title: "Panel schließen",
                id: "usage.close", action: onClose)
        }
        .frame(height: HorizontalPanelLayout.headerHeight)
        .padding(.horizontal, HorizontalPanelLayout.headerHorizontalPadding)
        .background(PanelDragRegion())
    }
}

extension UsageOverviewView {
    /// The usage symbol, shared with the rail header button.
    static let symbolName = "gauge.with.dots.needle.33percent"
}

extension UsageOverviewContent {
    static let noNewerDataText = "Keine neueren Daten"

    @MainActor
    static func from(_ accounts: [AccountsModel.Account]) -> UsageOverviewContent {
        UsageOverviewPresenter.content(
            entries: accounts.map {
                UsageOverviewAccountInput(
                    id: $0.id,
                    displayName: $0.displayName,
                    descriptor: $0.descriptor,
                    signIn: $0.signIn,
                    quota: $0.quota,
                    hasInaccessibleKey: $0.key == .inaccessible)
            },
            providerFacts: Dictionary(
                uniqueKeysWithValues: accounts.compactMap { account in
                    account.providerFacts.map { (account.id, $0) }
                }),
            consumption: Dictionary(
                uniqueKeysWithValues: accounts.compactMap { account in
                    account.consumption.map { (account.id, $0) }
                }),
            organization: Dictionary(
                uniqueKeysWithValues: accounts.compactMap { account in
                    account.organization.map { (account.id, $0) }
                }))
    }
}

/// Cards and footer without the scroll view, so the panel controller can
/// measure the height the window needs.
struct UsageOverviewBody: View {
    let content: UsageOverviewContent
    let onSignInSettings: () -> Void
    /// Shown next to the first card's "Stand" line (or above the cards).
    var refreshNotice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: UsageOverviewLayout.cardSpacing) {
            if let empty = content.emptyText {
                Text(empty)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PanelPalette.text)
                    .padding(.top, 4)
            }
            if refreshNotice != nil, content.cards.allSatisfy({ $0.ageText == nil }) {
                noticeText
            }
            ForEach(content.cards) { card in
                UsageOverviewCardView(
                    card: card,
                    refreshNotice: card.ageText != nil
                        && card.id == content.cards.first(where: { $0.ageText != nil })?.id
                        ? refreshNotice : nil)
            }
            if let footer = content.footerText {
                VStack(alignment: .leading, spacing: 6) {
                    Text(footer)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PanelPalette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    PanelButton(
                        title: content.linkTitle,
                        id: "usage.signInSettings", action: onSignInSettings
                    ) {
                        HStack(spacing: 4) {
                            Text(content.linkTitle)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PanelPalette.text)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(content.linkTitle)
                }
                .padding(.top, 4)
                .padding(.horizontal, 2)
            }
        }
        .padding(UsageOverviewLayout.horizontalPadding)
        .frame(width: UsageOverviewLayout.width, alignment: .leading)
    }

    private var noticeText: some View {
        Text(refreshNotice ?? "")
            .font(.system(size: 10))
            .foregroundStyle(PanelPalette.secondaryText)
    }
}

/// One provider: name, plan, then each limit as label and remaining share,
/// a full-width bar and the reset time below.
struct UsageOverviewCardView: View {
    let card: UsageOverviewCard
    var refreshNotice: String?

    /// The card is one accessibility element, so a shown refresh notice
    /// must be part of its label or VoiceOver never reads it.
    static func accessibilityLabel(_ card: UsageOverviewCard, refreshNotice: String?) -> String {
        [card.accessibilityLabel, refreshNotice].compactMap { $0 }.joined(separator: "; ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PanelPalette.text)
                    .lineLimit(1)
                if let plan = card.planText {
                    Text(plan)
                        .font(.system(size: 11))
                        .foregroundStyle(PanelPalette.secondaryText)
                        .lineLimit(1)
                }
            }
            if let note = card.note {
                Text(note)
                    .font(UsageTypography.note)
                    .foregroundStyle(PanelPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(card.metrics) { metric in
                UsageOverviewLimitView(metric: metric)
            }
            if let age = card.ageText {
                HStack(spacing: 6) {
                    Text(age)
                        .foregroundStyle(PanelPalette.secondaryText.opacity(0.8))
                    if let refreshNotice {
                        Text("· " + refreshNotice)
                            .foregroundStyle(PanelPalette.secondaryText)
                    }
                }
                .font(UsageTypography.age)
            }
        }
        .padding(UsageOverviewLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: UsageOverviewLayout.cornerRadius, style: .continuous)
                .fill(.white.opacity(0.05))
        }
        .overlay {
            RoundedRectangle(cornerRadius: UsageOverviewLayout.cornerRadius, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(card, refreshNotice: refreshNotice))
    }
}

/// The faces of a usage limit, shared by the overview and the session hover
/// card so both read alike (brand rule: text face for words, numbers with
/// monospaced digits, no mono lines).
enum UsageTypography {
    static let label = Font.system(size: 11.5)
    static let value = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let detail = Font.system(size: 10.5)
    static let note = Font.system(size: 11)
    static let age = Font.system(size: 10)
}

struct UsageOverviewLimitView: View {
    let metric: UsageOverviewMetric
    static let staleOpacity: Double = 0.45

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(metric.label)
                    .font(UsageTypography.label)
                    .foregroundStyle(PanelPalette.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(metric.value)
                    .font(UsageTypography.value)
                    .foregroundStyle(metric.isStale ? PanelPalette.secondaryText : PanelPalette.text)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let fraction = metric.remainingFraction {
                // The hover card's bar: quota is neutral chrome, never a
                // session-state colour. A stale value is dimmed so it never
                // reads as live.
                UsageQuotaBar(remainingFraction: fraction)
                    .opacity(metric.isStale ? UsageOverviewLimitView.staleOpacity : 1)
            }
            if let detail = metric.detail {
                Text(detail)
                    .font(UsageTypography.detail)
                    .foregroundStyle(PanelPalette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
