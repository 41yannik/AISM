import AppKit
import SwiftUI
import AppCore
import InstallerKit
import UIModel

/// What the setup pages can ask the app to do. Mirrors the relevant part of
/// `SettingsActions`, so the permission buttons do exactly what they do in
/// the settings.
struct OnboardingActions {
    var requestAccessibility: () -> Void = {}
    var requestScreenRecording: () -> Void = {}
    /// The panes behind "Ändern" on a granted permission.
    var openAccessibilitySettings: () -> Void = {}
    var openScreenRecordingSettings: () -> Void = {}
    var openAutomationSettings: () -> Void = {}
    var openLoginItemSettings: () -> Void = {}
    var openSettings: (SettingsPane) -> Void = { _ in }
}

/// First-run setup, built from the same parts as the settings window: native
/// grouped forms, the recorded `Settings*` controls, the dark glass window and
/// the panel's state colours. Three pages, one decision area each:
/// Willkommen (nothing to decide), Deine Tools (the integration consent) and
/// Funktionen (permissions and preferences). Each page fits the minimum window
/// without scrolling; every choice names the settings page where it can be
/// changed later.
struct OnboardingView: View {
    @ObservedObject var setup: OnboardingSetupModel
    @ObservedObject var model: SettingsModel
    @ObservedObject var loginStart: LoginStartModel
    @ObservedObject var accounts: AccountsModel
    @ObservedObject var ax: AXSettingsModel
    @ObservedObject var screenRecording: ScreenRecordingSettingsModel
    let signingStatus: AppSigningStatus
    let actions: OnboardingActions
    let onComplete: () -> Void

    @State private var showsNotInstalled = false

    var body: some View {
        VStack(spacing: 0) {
            header
            page
            Divider()
            footer
        }
        .frame(
            minWidth: OnboardingWindowLayout.minimumContentSize.width,
            maxWidth: .infinity,
            minHeight: OnboardingWindowLayout.minimumContentSize.height,
            maxHeight: .infinity
        )
        .glassWindowBackground()
        .onAppear { refreshPermissions() }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification)
        ) { _ in refreshPermissions() }
        // The self-test runs when the last page appears, after the consent
        // was applied on the page before; it never gates finishing.
        .task(id: setup.step) {
            if setup.step == .features, setup.selfTest == .notRun {
                await setup.runSelfTest()
            }
        }
    }

    private func refreshPermissions() {
        ax.poll(notify: false)
        screenRecording.refresh()
        loginStart.refresh()
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(BrandTypography.title(22))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Text(
                    String(
                        format: t("onboarding.step", "Schritt %d von %d"),
                        setup.step.number, OnboardingStep.count)
                )
                .font(BrandTypography.mono(11))
                .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(OnboardingStep.allCases, id: \.self) { step in
                        Capsule()
                            .fill(
                                step.number <= setup.step.number
                                    ? WindowPalette.affirmative : Color.secondary.opacity(0.3)
                            )
                            .frame(width: 22, height: 4)
                    }
                }
                .accessibilityHidden(true)
            }
            Text(intro)
                .font(BrandTypography.body(13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 2)
    }

    private var title: String {
        switch setup.step {
        case .welcome: return t("onboarding.welcome.title", "Deine KI-Sessions. Lokal im Blick.")
        case .tools: return t("onboarding.tools.title", "Deine Tools")
        case .features: return t("onboarding.features.title", "Funktionen")
        }
    }

    private var intro: String {
        switch setup.step {
        case .welcome:
            return t(
                "onboarding.welcome.intro",
                "AISM zeigt in der Menüleiste, welche KI-Coding-Sessions arbeiten, auf dich warten oder fertig sind.")
        case .tools:
            return t(
                "onboarding.tools.intro",
                "AISM erkennt lokal, welche KI-Tools installiert sind, und liest nur deren Statussignale.")
        case .features:
            return t(
                "onboarding.features.intro",
                "Wähle, was AISM dürfen soll. Alles ist optional und jederzeit änderbar.")
        }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch setup.step {
        case .welcome: welcomePage
        case .tools: toolsPage
        case .features: featuresPage
        }
    }

    private var welcomePage: some View {
        Form {
            Section {
                fact(
                    "square.stack.3d.up.fill",
                    t("onboarding.welcome.fact.status", "Status auf einen Blick"),
                    t(
                        "onboarding.welcome.fact.status.detail",
                        "Mehrere Sessions, ein Überblick: arbeitet, wartet, fertig."))
                fact(
                    "lock.fill",
                    t("onboarding.welcome.fact.local", "Bleibt auf diesem Mac"),
                    L10n.text(
                        "settings.info.summary",
                        default:
                            "Sessionstatus wird ausschließlich auf diesem Mac verarbeitet. Keine Telemetrie, kein AISM-Konto, kein Cloud-Abgleich."
                    ))
                fact(
                    "eye.slash.fill",
                    t("onboarding.welcome.fact.content", "Keine Inhalte"),
                    t(
                        "onboarding.welcome.fact.content.detail",
                        "Prompts und Antworten werden weder gelesen noch gespeichert."))
            }
            Section(t("onboarding.welcome.preview", "So sieht der Status aus")) {
                OnboardingPanelMiniature(
                    signalPresentation: model.signalPresentation,
                    caption: t(
                        "onboarding.welcome.preview.caption",
                        "Beispiel mit erfundenen Sessions. Zeigst du auf einen Punkt, erscheint seine Karte. Ein Klick springt ins Fenster."
                    ),
                    accessibilityText: t(
                        "onboarding.welcome.preview.label",
                        "Beispiel: AISM-Panel mit vier Sessions und der Karte einer Session"),
                    legendText: legendText)
            }
        }
        .glassForm()
    }

    private var toolsPage: some View {
        let overview = OnboardingToolsProjection.overview(
            accounts: accounts.accounts, integrations: model.providerIntegrations,
            integrationConsent: setup.state.integrationConsent)
        return Form {
            Section {
                if overview.hasDetectedTool {
                    ForEach(overview.detected) { toolRow($0) }
                } else {
                    Text(
                        t(
                            "onboarding.tools.none",
                            "Noch kein unterstütztes Tool gefunden. AISM erkennt neue Tools automatisch.")
                    )
                    .foregroundStyle(.secondary)
                }
                if !overview.notInstalled.isEmpty {
                    DisclosureGroup(
                        String(
                            format: t("onboarding.tools.notInstalled", "Nicht installiert (%d)"),
                            overview.notInstalled.count),
                        isExpanded: $showsNotInstalled
                    ) {
                        ForEach(overview.notInstalled) { toolRow($0) }
                    }
                }
            } header: {
                Text(t("onboarding.tools.detected", "Erkannte Tools"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !overview.legend.isEmpty {
                        legendParagraph(overview.legend)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Text(
                            t(
                                "onboarding.tools.signIn",
                                "Anmeldung und Nutzungslimits findest du unter Einstellungen › Anbieter."))
                        Spacer(minLength: 0)
                        SettingsButton(
                            t("onboarding.tools.openProviders", "Anbieter öffnen"),
                            id: "onboarding.openProviders"
                        ) {
                            actions.openSettings(.providers)
                        }
                    }
                }
            }

            Section {
                SettingsToggle(
                    OnboardingChoices.integrationConsent.title,
                    id: "onboarding.integrationConsent",
                    isOn: Binding(
                        get: { setup.state.integrationConsent },
                        set: { setup.setIntegrationConsent($0) }))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        OnboardingChoices.integrationConsent.detail + " "
                            + t("onboarding.tools.changeLater", "Änderbar unter ")
                            + OnboardingChoices.integrationConsent.settingsLocation + ".")
                    if !setup.state.integrationConsent {
                        Text(OnboardingChoices.integrationConsent.declinedNote)
                            .foregroundStyle(.orange)
                    }
                    if let warning = setup.integrationWarning {
                        Text(warning).foregroundStyle(.red)
                    }
                }
            }
        }
        .glassForm()
    }

    private var featuresPage: some View {
        let rows = OnboardingFeaturesProjection.rows(
            accessibility: ax.state,
            screenRecordingGranted: screenRecording.isGranted,
            loginStart: loginStart.state,
            signalPresentation: model.signalPresentation)
        return Form {
            Section {
                ForEach(rows) { featureRow($0) }
                if setup.selfTest != .notRun { selfTestRow }
            }
        }
        .glassForm()
    }

    // MARK: Rows

    private func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(BrandTypography.label(14))
                .foregroundStyle(PanelPalette.text)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(BrandTypography.label(13))
                Text(detail)
                    .font(BrandTypography.body(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func legendText(_ state: SessionSignalState) -> String {
        switch state {
        case .working: return t("onboarding.state.working", "arbeitet")
        case .needsInput: return t("onboarding.state.needsInput", "wartet auf dich")
        case .finished: return t("onboarding.state.finished", "fertig")
        default: return t("onboarding.state.uncertain", "unklar, AISM rät nicht")
        }
    }

    /// The status words explained in one flowing paragraph: one line per word
    /// would push the consent off the smallest window.
    private func legendParagraph(_ entries: [OnboardingToolsLegendEntry]) -> Text {
        var text = Text(verbatim: "")
        for (index, entry) in entries.enumerated() {
            if index > 0 { text = text + Text(verbatim: " ") }
            text =
                text + Text(verbatim: entry.label).fontWeight(.semibold)
                + Text(verbatim: ": " + entry.explanation)
        }
        return text
    }

    private func toolRow(_ tool: OnboardingToolRow) -> some View {
        HStack(spacing: 8) {
            Text(tool.name)
            if let version = tool.version {
                Text(version)
                    .font(BrandTypography.mono(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(tool.detail)
                .font(BrandTypography.body(12))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func featureRow(_ row: OnboardingFeatureRow) -> some View {
        let feature = row.feature
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(feature.title).font(BrandTypography.label(13))
                if let permission = feature.permission {
                    Text(permission)
                        .font(BrandTypography.body(11))
                        .foregroundStyle(.secondary)
                }
                if showsStatus(row) { statusLabel(row) }
                Spacer(minLength: 8)
                control(for: row)
            }
            Text(([feature.purpose] + [feature.never].compactMap { $0 }).joined(separator: " "))
                .font(BrandTypography.body(12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let note = note(for: row) {
                Text(note)
                    .font(BrandTypography.body(11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
        .help(feature.settingsLocation)
    }

    private func showsStatus(_ row: OnboardingFeatureRow) -> Bool {
        switch row.feature.kind {
        case .windowJump, .terminalTab, .windowTitles: return true
        case .startAtLogin: return row.status == .awaitingApproval || row.status == .unavailable
        case .signalPresentation: return false
        }
    }

    private func statusLabel(_ row: OnboardingFeatureRow) -> some View {
        Label(row.statusText, systemImage: symbol(row.status))
            .font(BrandTypography.body(11))
            .foregroundStyle(tint(row.status))
    }

    private func symbol(_ status: OnboardingFeatureStatus) -> String {
        switch status {
        case .granted, .on: return "checkmark.circle.fill"
        case .notGranted: return "exclamationmark.circle.fill"
        case .askedOnUse, .checking, .awaitingApproval: return "clock"
        case .off, .unavailable: return "minus.circle"
        }
    }

    private func tint(_ status: OnboardingFeatureStatus) -> Color {
        switch status {
        case .granted, .on: return WindowPalette.affirmative
        case .notGranted: return .orange
        case .askedOnUse, .checking, .awaitingApproval, .off, .unavailable: return .secondary
        }
    }

    private func note(for row: OnboardingFeatureRow) -> String? {
        if row.feature.kind == .windowJump, signingStatus == .adHoc, row.status != .granted {
            return t(
                "onboarding.features.adHoc",
                "Diese Testversion ist ad hoc signiert: Die Freigabe kann nach einem Neubau erneut nötig sein.")
        }
        return row.note
    }

    @ViewBuilder private func control(for row: OnboardingFeatureRow) -> some View {
        switch row.feature.kind {
        case .windowJump:
            // macOS cannot take a permission back on request, so a granted one
            // offers the System Settings pane where the user can change it.
            if row.status == .granted {
                SettingsButton(
                    t("onboarding.change", "Ändern"),
                    id: "onboarding.openAccessibility",
                    action: actions.openAccessibilitySettings)
            } else {
                SettingsButton(
                    t("onboarding.allow", "Erlauben"),
                    id: "onboarding.requestAccessibility",
                    action: actions.requestAccessibility)
            }
        case .terminalTab:
            SettingsButton(
                t("onboarding.openSystemSettings", "Systemeinstellungen öffnen"),
                id: "onboarding.openAutomation",
                action: actions.openAutomationSettings)
        case .windowTitles:
            if row.status == .granted {
                SettingsButton(
                    t("onboarding.change", "Ändern"),
                    id: "onboarding.openScreenRecording",
                    action: actions.openScreenRecordingSettings)
            } else {
                SettingsButton(
                    t("onboarding.allow", "Erlauben"),
                    id: "onboarding.requestScreenRecording",
                    action: actions.requestScreenRecording)
            }
        case .startAtLogin:
            HStack(spacing: 8) {
                if row.status == .awaitingApproval {
                    SettingsButton(
                        t("onboarding.openSystemSettings", "Systemeinstellungen öffnen"),
                        id: "onboarding.approveLoginItem",
                        action: actions.openLoginItemSettings)
                }
                SettingsToggle(
                    row.feature.title, id: "onboarding.startAtLogin",
                    isOn: Binding(
                        get: { loginStart.state == .enabled || loginStart.state == .requiresApproval },
                        set: { loginStart.setEnabled($0) })
                )
                .labelsHidden()
                .disabled(loginStart.state == .notSupported)
            }
        case .signalPresentation:
            SettingsPicker(
                row.feature.title, id: "onboarding.signalPresentation",
                selection: Binding(
                    get: { model.signalPresentation },
                    set: { model.setSignalPresentation($0) }),
                options: SignalPresentation.allCases.map { (value: $0, label: $0.label) }
            )
            .labelsHidden()
            .frame(width: 120)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            if setup.step.previous != nil {
                SettingsButton(t("onboarding.back", "Zurück"), id: "onboarding.back") {
                    setup.goBack()
                }
            }
            if setup.step == .features {
                Text(OnboardingChoices.changeLaterNote)
                    .font(BrandTypography.body(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if setup.state.canFinish {
                SettingsButton(
                    t("onboarding.finish", "Fertig"), id: "onboarding.finish",
                    prominent: true
                ) {
                    if setup.finish() { onComplete() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(setup.isRunningSelfTest)
            } else {
                SettingsButton(
                    t("onboarding.next", "Weiter"), id: "onboarding.next",
                    prominent: true
                ) { setup.advance() }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    /// Success only when every check passed. A failed or skipped test is an
    /// orange warning with the way forward, never a green tick.
    @ViewBuilder private var selfTestRow: some View {
        HStack(spacing: 8) { selfTestSummary }
    }

    @ViewBuilder private var selfTestSummary: some View {
        switch setup.selfTest {
        case .notRun:
            EmptyView()
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(t("onboarding.test.running", "Lokaler Test läuft …"))
                    .font(BrandTypography.body(12)).foregroundStyle(.secondary)
            }
        case .passed(let duration):
            Label(
                String(
                    format: t("onboarding.test.passed", "Lokaler Test bestanden (%.2f s)"),
                    duration),
                systemImage: "checkmark.circle.fill"
            )
            .font(BrandTypography.body(12))
            .foregroundStyle(WindowPalette.affirmative)
        case .failed(let failures):
            HStack(spacing: 8) {
                Label(
                    String(
                        format: t("onboarding.test.failed", "Lokaler Test nicht bestanden: %@"),
                        failures.map(\.title).joined(separator: ", ")),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(BrandTypography.body(12))
                .foregroundStyle(.orange)
                .lineLimit(2)
                .help(failures.map { "\($0.title): \($0.detail)" }.joined(separator: "\n"))
                SettingsButton(
                    t("onboarding.test.again", "Erneut prüfen"),
                    id: "onboarding.rerunSelfTest"
                ) {
                    Task { await setup.runSelfTest() }
                }
                SettingsButton(
                    t("onboarding.openSettings", "Einstellungen öffnen"),
                    id: "onboarding.openSettingsAfterFailure"
                ) {
                    actions.openSettings(.providers)
                }
            }
        case .integrationDeclined:
            HStack(spacing: 8) {
                Label(
                    t("onboarding.test.declined", "Ohne Einbindung kommt kein Status an."),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(BrandTypography.body(12))
                .foregroundStyle(.orange)
                .lineLimit(2)
                SettingsButton(
                    t("onboarding.openSettings", "Einstellungen öffnen"),
                    id: "onboarding.openSettingsAfterDecline"
                ) {
                    actions.openSettings(.privacy)
                }
            }
        }
    }

    private func t(_ key: String, _ german: String) -> String {
        L10n.text(key, default: german)
    }
}
