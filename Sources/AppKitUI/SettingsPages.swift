import AppKit
import SwiftUI
import AccountKit
import AppCore
import DomainCore
import InstallerKit
import UIModel

// The six settings pages (plan docs/superpowers/plans/
// 2026-10-01-usage-limits-and-settings-redesign.md, part C). Every control
// changes something a user can observe; a control that cannot act right now
// is hidden or says why in its row, never just greyed out.

// MARK: - Allgemein

struct GeneralSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var loginStart: LoginStartModel
    let actions: SettingsActions
    @StateObject private var recorder = HotkeyRecorder()

    var body: some View {
        Form {
            Section {
                SettingsToggle(
                    "Beim Anmelden starten", id: "general.startAtLogin",
                    isOn: Binding(
                        get: { loginStart.state == .enabled || loginStart.state == .requiresApproval },
                        set: { loginStart.setEnabled($0) })
                )
                .disabled(loginStart.state == .notSupported)
                if loginStart.state == .requiresApproval {
                    LabeledContent("Wartet auf deine Freigabe") {
                        SettingsButton(
                            "Systemeinstellungen öffnen", id: "general.approveLoginItem",
                            action: actions.openLoginItemSettings)
                    }
                }
            } header: {
                Text("Start")
            } footer: {
                if loginStart.state == .notSupported {
                    Text("Nur verfügbar, wenn AISM als signierte App läuft.")
                } else if let error = loginStart.lastError {
                    Text(error).foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("Panel ein- und ausblenden") {
                    HStack(spacing: 8) {
                        ShortcutField(
                            text: recorder.isRecording
                                ? "Kombination drücken …"
                                : (model.hotkeyDisabled ? "Kein Kürzel" : model.hotkeyDisplay),
                            isRecording: recorder.isRecording)
                        if recorder.isRecording {
                            SettingsButton("Abbrechen", id: "general.cancelRecording") { recorder.cancel() }
                        } else {
                            SettingsButton("Aufnehmen", id: "general.recordShortcut") { startRecording() }
                            if !model.hotkeyDisabled {
                                SettingsButton("Entfernen", id: "general.removeShortcut") {
                                    model.setHotkeyDisabled(true)
                                }
                            }
                        }
                    }
                }
                SettingsToggle(
                    "Nutzungslimits im Panel", id: "general.usageButton",
                    isOn: Binding(
                        get: { model.showsUsageButton },
                        set: { model.setShowsUsageButton($0) }))
                SettingsPicker(
                    "Signaldarstellung", id: "general.signalPresentation",
                    selection: Binding(
                        get: { model.signalPresentation },
                        set: { model.setSignalPresentation($0) }),
                    options: SignalPresentation.allCases.map { (value: $0, label: $0.label) })
                LabeledContent("Panelposition") {
                    SettingsButton(
                        "Zurücksetzen", id: "general.resetPanelPosition",
                        action: actions.resetPanelPosition)
                }
            } header: {
                Text("Panel")
            } footer: {
                if let hint = recorder.captureHint ?? model.hotkeyError ?? model.hotkeyInactiveReason {
                    Text(hint).foregroundStyle(.red)
                } else {
                    Text(
                        "Ein Kürzel braucht mindestens eine Modifikatortaste, z. B. ⌥⌘M. Das Tachometer-Symbol im Panel öffnet die Nutzungslimits. Symbole zeigen den Status zusätzlich als Form mit eigener Bewegung; bei „Bewegung reduzieren“ bleiben sie still."
                    )
                }
            }

            Section {
                ForEach(actions.hoverUsageProviders(), id: \.id) { provider in
                    SettingsPicker(
                        provider.displayName, id: "general.hoverUsage.\(provider.id)",
                        selection: Binding(
                            get: { model.usageAccountMode(for: provider.id) },
                            set: { model.setUsageAccountMode($0, for: provider.id) }),
                        options: SettingsModel.allowedUsageModes(for: provider.id)
                            .map { (value: $0, label: $0.label) })
                }
            } header: {
                Text("Nutzung in der Hoverkarte")
            } footer: {
                Text(
                    "Abo zeigt die Restlimits des Kontos wie in der Nutzungsübersicht, API die Tokens der Session. Automatisch entscheidet nach dem, was die Session meldet; ein Abo-Anbieter zeigt dann sein Kontingent, nie Tokens."
                )
            }
        }
        .glassForm()
        .onDisappear { recorder.cancel() }
    }

    /// The registered chord would swallow the keypress being recorded, so
    /// the registration pauses for the capture. "Kein Kürzel" is switched
    /// back on first, so recording always ends with a working shortcut.
    private func startRecording() {
        if model.hotkeyDisabled { model.setHotkeyDisabled(false) }
        model.suspendHotkeyForCapture()
        recorder.begin(
            in: NSApp.keyWindow,
            onCapture: { spec in
                model.applyHotkeySpec(spec)
                if model.hotkeyError != nil { model.resumeHotkeyAfterCapture() }
            },
            onCancel: { model.cancelHotkeyCapture() })
    }
}

/// The recorded shortcut, drawn like a System Settings key field.
struct ShortcutField: View {
    let text: String
    let isRecording: Bool

    var body: some View {
        Text(text)
            .font(.system(.body, design: .rounded).monospacedDigit())
            .foregroundStyle(isRecording ? WindowPalette.affirmative : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(minWidth: 110)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: GlassRadius.control))
            .overlay {
                RoundedRectangle(cornerRadius: GlassRadius.control)
                    .stroke(isRecording ? WindowPalette.affirmative : .clear, lineWidth: 1.5)
            }
            .accessibilityLabel("Tastenkürzel: \(text)")
    }
}

// MARK: - Anbieter

struct ProvidersSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var accounts: AccountsModel
    @State private var detailID: String?
    @State private var showsNotInstalled = false
    /// The client whose leftover key the user asked to remove (plan F7).
    @State private var removalCandidate: ProviderSettingsRow?

    private var rows: [ProviderSettingsRow] {
        ProviderSettingsProjection.rows(
            accounts: accounts.accounts, integrations: model.providerIntegrations,
            storedUnsupportedKeys: accounts.storedUnsupportedKeys)
    }

    var body: some View {
        Form {
            ForEach(ProviderSettingsRow.Group.allCases, id: \.self) { group in
                let members = rows.filter { $0.group == group }
                if !members.isEmpty {
                    if group == .notInstalled {
                        Section {
                            DisclosureGroup(
                                "\(group.title) (\(members.count))",
                                isExpanded: $showsNotInstalled
                            ) {
                                ForEach(members) { row in providerRow(row) }
                            }
                        }
                    } else {
                        Section(group.title) {
                            ForEach(members) { row in providerRow(row) }
                        }
                    }
                }
            }
            if let message = accounts.lastActionMessage {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .glassForm()
        .alert(
            "Gespeicherten Schlüssel für \(removalCandidate?.name ?? "") entfernen?",
            isPresented: Binding(
                get: { removalCandidate != nil },
                set: { if !$0 { removalCandidate = nil } })
        ) {
            Button("Abbrechen", role: .cancel) { removalCandidate = nil }
            Button("Entfernen", role: .destructive) {
                // The stored key is under the account's id, not the row's client id.
                if let account = removalCandidate?.unsupportedAccount {
                    accounts.removeUnsupportedKey(for: account.id)
                }
                removalCandidate = nil
            }
        } message: {
            Text("AISM nutzt diesen Schlüssel nicht mehr. Er wird aus dem macOS-Schlüsselbund gelöscht.")
        }
        .toolbar {
            ToolbarItem {
                SettingsButton(
                    "Anmeldestatus und Statusquellen neu prüfen",
                    id: "providers.refresh", systemImage: "arrow.clockwise"
                ) {
                    accounts.refresh(force: true)
                    model.refresh()
                }
            }
        }
        .sheet(
            item: Binding(
                get: { detailID.flatMap { id in rows.first { $0.id == id } } },
                set: { detailID = $0?.id })
        ) { row in
            ProviderDetailSheet(row: row, accounts: accounts) { detailID = nil }
        }
        .onAppear { accounts.surfaceDidOpen("settings.providers") }
        .onDisappear { accounts.surfaceDidClose("settings.providers") }
    }

    private func providerRow(_ row: ProviderSettingsRow) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                }
                HStack(spacing: 4) {
                    if row.account?.isVerified == true {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(WindowPalette.affirmative)
                    }
                    Text(row.statusText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                // P7b: an inaccessible API key stays visible even when the CLI
                // sign-in is connected.
                if let keyAccess = row.keyAccessText {
                    Text(keyAccess)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // The organization method's own line (ADR-021 amendment
                // 2026-10-08); the status text above stays the default method's.
                if let organization = row.organizationText {
                    Text(organization)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("providers.organization.\(row.id)")
                }
                // A client AISM keeps no usage account for (plan F7).
                if let unsupported = row.unsupportedText {
                    Text(unsupported)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("providers.unsupported.\(row.id)")
                }
            }
            Spacer(minLength: 8)
            rowAction(row)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func rowAction(_ row: ProviderSettingsRow) -> some View {
        if let account = row.account {
            if accounts.signingIn.contains(account.id) || accounts.browserSigningIn.contains(account.id) {
                ProgressView().controlSize(.small)
                SettingsButton("Abbrechen", id: "providers.cancelSignIn.\(account.id)") {
                    accounts.cancelCLISignIn(account.id)
                    accounts.cancelBrowserSignIn(account.id)
                }
            } else if accounts.handingOverKey.contains(account.id) {
                // The key is on its way to the client; nothing to cancel.
                ProgressView().controlSize(.small)
            } else if account.signIn == .unknown {
                // Not checked yet: offering "Anmelden" here would invite a
                // second login for an account that may already be signed in.
                ProgressView().controlSize(.small)
            } else if account.signIn == .keyInaccessible || account.hasInaccessibleSecret {
                // P7b: any inaccessible Keychain slot (key or organization,
                // even beside a connected CLI sign-in) keeps "Zugriff erlauben …"
                // directly reachable in the row.
                SettingsButton("Zugriff erlauben …", id: "providers.authorize.\(account.id)") {
                    Task { await accounts.authorizeKeychainAccess(for: account.id) }
                }
                .help("macOS fragt einmal, ob AISM den gespeicherten Schlüssel lesen darf")
                // The sheet keeps „Entfernen“ and „Ersetzen“ reachable.
                SettingsButton(
                    "Details", id: "providers.details.\(row.id)",
                    kind: .presents("Anbieterdetails")
                ) { detailID = row.id }
            } else if row.group == .signedIn {
                SettingsButton(
                    "Details", id: "providers.details.\(row.id)",
                    kind: .presents("Anbieterdetails")
                ) { detailID = row.id }
            } else if row.group == .available || row.group == .unverified {
                // Every catalog row keeps ProviderDetailSheet reachable beside
                // the primary sign-in action (manual API/Admin keys, Console
                // login, Codex key hand-over, further accounts).
                signInAction(row, account: account)
                if showsSecondaryDetailsButton(account) {
                    SettingsButton(
                        "Details", id: "providers.details.\(row.id)",
                        kind: .presents("Anbieterdetails")
                    ) { detailID = row.id }
                }
            } else if row.group == .notInstalled {
                SettingsButton(
                    "Details", id: "providers.details.\(row.id)",
                    kind: .presents("Anbieterdetails")
                ) { detailID = row.id }
            }
        } else if row.hasStoredKey {
            // A key saved before the account was dropped (plan F7): only
            // the user removes it, after a confirmation.
            SettingsButton(
                "Gespeicherten Schlüssel entfernen …", id: "providers.removeStoredKey.\(row.id)",
                role: .destructive, kind: .presents("Schlüssel entfernen")
            ) { removalCandidate = row }
        }
    }

    /// True when `signInAction` renders a sign-in button rather than falling
    /// back to `"Details"` (a missing CLI binary renders `"Details"` directly
    /// inside `signInAction`).
    private func showsSecondaryDetailsButton(_ account: AccountsModel.Account) -> Bool {
        switch account.descriptor.signInCapability {
        case .terminalCLI, .backgroundCLI:
            return accounts.canSignIn(account.id)
        case .oauthPKCE, .apiKeyPage:
            return true
        }
    }

    /// The row's "Anmelden" per catalog route. A CLI route whose program is
    /// missing has no CLI sign-in to start; its row opens the sheet ("Details"),
    /// which names the missing program and takes an API or admin key.
    @ViewBuilder private func signInAction(_ row: ProviderSettingsRow, account: AccountsModel.Account)
        -> some View
    {
        let id = account.id
        switch account.descriptor.signInCapability {
        case .backgroundCLI(let command, _, _):
            if accounts.canSignIn(id) {
                SettingsButton("Anmelden", id: "providers.signIn.\(id)", prominent: true) {
                    accounts.startCLISignIn(id)
                }
                .help("Öffnet die Anmeldeseite des Anbieters im Browser")
            } else {
                SettingsButton(
                    "Details", id: "providers.details.\(row.id)",
                    kind: .presents("Anbieterdetails")
                ) { detailID = row.id }
                .help("Programm „\(command)“ nicht gefunden. Details und Schlüssel öffnen")
            }
        case .terminalCLI(let command, let instruction, _):
            if accounts.canSignIn(id) {
                // The sheet opens with it so the instruction is in view
                // while the Terminal window is.
                SettingsButton("Anmelden", id: "providers.signIn.\(id)", prominent: true) {
                    Task { await accounts.startTerminalSignIn(id) }
                    if ProviderDetailSheet.signInOpensDetails(account.descriptor) { detailID = row.id }
                }
                .help(
                    account.descriptor.terminalSignInCommand.isEmpty
                        ? "Öffnet „\(command)“ in einem Terminal-Fenster; dort „\(instruction)“ eingeben"
                        : "Öffnet ein Terminal-Fenster; dort „\(instruction)“ eingeben")
            } else {
                SettingsButton(
                    "Details", id: "providers.details.\(row.id)",
                    kind: .presents("Anbieterdetails")
                ) { detailID = row.id }
                .help("Programm „\(command)“ nicht gefunden. API-Schlüssel hinterlegen")
            }
        case .oauthPKCE:
            SettingsButton("Anmelden", id: "providers.signIn.\(id)", prominent: true) {
                Task { await accounts.signInWithBrowser(for: id) }
            }
            .help("Öffnet die Anmeldeseite von \(account.descriptor.displayName) im Browser")
        case .apiKeyPage(_, let kind):
            // Opens the page and the sheet with the paste field at once.
            SettingsButton(
                ProviderDetailSheet.keyPageRowLabel(kind), id: "providers.signIn.\(id)", prominent: true
            ) {
                accounts.startKeyPageSignIn(id)
                if ProviderDetailSheet.signInOpensDetails(account.descriptor) { detailID = row.id }
            }
            .help(ProviderDetailSheet.keyPageHelp(account.descriptor.displayName, kind: kind))
        }
    }
}

/// One provider in detail: state, plan, limit availability, status source,
/// and the secondary actions that do not belong in the list row.
struct ProviderDetailSheet: View {
    let row: ProviderSettingsRow
    @ObservedObject var accounts: AccountsModel
    let onDone: () -> Void
    @State private var keyText = ""
    /// The user chose to replace the stored key: the field shows instead of
    /// the stored-key row.
    @State private var replacesKey = false
    @State private var confirmsRemoval = false
    @State private var confirmsSignOut = false
    @State private var confirmsKeyHandOver = false
    /// The opt-in organization method (ADR-021 amendment 2026-10-08): the
    /// admin or management key is typed behind its own disclosure, never
    /// read back, and xAI's team id beside it.
    @State private var organizationKeyText = ""
    @State private var organizationTeamText = ""
    @State private var editsOrganizationKey = false
    @State private var confirmsOrganizationRemoval = false
    /// Multi-account instance controls (plan P8b).
    @State private var addsInstance = false
    @State private var newInstanceLabel = ""
    @State private var confirmsInstanceRemoval = false

    private var account: AccountsModel.Account? {
        row.account.flatMap { accounts.account(id: $0.id) }
    }

    var body: some View {
        let actionMessage = account.flatMap { accounts.actionMessage(for: $0.id) }
        VStack(spacing: 0) {
            // Persistent feedback banner above the scrollable form so save,
            // validation, and login messages stay visible for every section.
            if let message = actionMessage {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("detail.actionMessage")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 2)
            }
            Form {
                Section {
                    LabeledContent("Status", value: currentRow.statusText)
                    if let limit = currentRow.limitText {
                        LabeledContent("Nutzungslimit", value: limit)
                    }
                    if row.account?.descriptor.id == "muse" {
                        Text(Self.museQuotaExplanation)
                            .font(BrandTypography.body())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let account = row.account, account.descriptor.id == "opencode",
                        !Self.hasStoredKey(account)
                    {
                        Text(Self.openCodeQuotaExplanation)
                            .font(BrandTypography.body())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if row.account?.descriptor.id == "grok" {
                        let hasOrg: Bool = {
                            if case .current? = row.account?.organization { return true }
                            return false
                        }()
                        Text(
                            UsageOverviewPresenter.grokQuotaNote(
                                hasFacts: false, hasOrganization: hasOrg)
                        )
                        .font(BrandTypography.body())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let integration = row.integration {
                        LabeledContent(
                            "Statusquelle",
                            value: ProviderSettingsRow.integrationText(integration))
                    }
                    if let version = row.integration?.detectedVersion {
                        LabeledContent("Version") {
                            Text(ProviderVersionText.display(version))
                                .font(.body.monospaced()).textSelection(.enabled)
                        }
                    }
                } header: {
                    Text(row.name).font(.title3.bold()).foregroundStyle(.primary)
                }
                // Two methods per account (ADR-021 A1), in a fixed order:
                // the sign-in, then the key, then the opt-in organization
                // method, then further account instances (P8b). While a login,
                // logout or hand-over runs, the sheet shows that one action alone.
                if let account {
                    if !accounts.handingOverKey.contains(account.id) {
                        signInSection(account)
                    }
                    if !accounts.signingIn.contains(account.id),
                        !accounts.signingOut.contains(account.id)
                    {
                        keySection(account)
                    }
                    if let source = account.descriptor.organizationSource, !accounts.isBusy(account.id) {
                        organizationSection(account, source: source)
                    }
                    if !accounts.isBusy(account.id),
                        accounts.canAddInstance(to: account.descriptor) || !account.instance.isFirst
                    {
                        instancesSection(account)
                    }
                }
            }
            .glassForm()
            // The form scrolls when both methods need more than the
            // smallest window gives; the button bar stays put. Reserve vertical
            // room for the top feedback banner so total sheet height stays <= 480 pt.
            .frame(
                maxHeight: SettingsWindowLayout.sheetFormMaximumHeight
                    - (actionMessage == nil ? 0 : 40))
            HStack {
                Spacer()
                SettingsButton("Fertig", id: "detail.done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460)
        .alert("Konto „\(row.name)“ entfernen?", isPresented: $confirmsInstanceRemoval) {
            Button("Abbrechen", role: .cancel) {}
            Button("Entfernen", role: .destructive) {
                if let account, accounts.removeAccountInstance(id: account.id, removeManagedRoot: false) {
                    onDone()
                }
            }
        } message: {
            Text(
                "AISM entfernt die gespeicherten Schlüssel dieses Kontos aus dem Schlüsselbund und löscht den Eintrag aus der Übersicht. Lokale Anmeldedateien des Clients bleiben erhalten."
            )
        }
        .alert("API-Schlüssel für \(row.name) entfernen?", isPresented: $confirmsRemoval) {
            Button("Abbrechen", role: .cancel) {}
            Button("Entfernen", role: .destructive) {
                if let account { accounts.removeAPIKey(for: account.id) }
            }
        } message: {
            Text("Der Schlüssel wird aus dem macOS-Schlüsselbund gelöscht.")
        }
        .alert("Admin-Schlüssel für \(row.name) entfernen?", isPresented: $confirmsOrganizationRemoval) {
            Button("Abbrechen", role: .cancel) {}
            Button("Entfernen", role: .destructive) {
                if let account { accounts.removeOrganizationKey(for: account.id) }
            }
        } message: {
            Text("Nur der Admin-Schlüssel wird aus dem macOS-Schlüsselbund gelöscht. Die Anmeldung und ein eigener API-Schlüssel bleiben.")
        }
        .alert("Bei \(row.name) abmelden?", isPresented: $confirmsSignOut) {
            Button("Abbrechen", role: .cancel) {}
            Button("Abmelden", role: .destructive) {
                if let account { accounts.startCLISignOut(account.id) }
            }
        } message: {
            Text(
                "Das Programm des Anbieters löscht seine gespeicherte Anmeldung. Laufende Sitzungen und andere Programme, die diese Anmeldung nutzen, sind danach ebenfalls abgemeldet."
            )
        }
        .alert("Schlüssel an \(Self.clientName(account)) übergeben?", isPresented: $confirmsKeyHandOver) {
            Button("Abbrechen", role: .cancel) {}
            Button("Übergeben") {
                if let account {
                    Task {
                        await accounts.handKeyToClient(
                            account.id, confirmation: .userConfirmedReplacingClientSignIn)
                    }
                }
            }
        } message: {
            Text(Self.handOverDisclosure(account))
        }
    }

    private var currentRow: ProviderSettingsRow {
        ProviderSettingsRow(
            id: row.id, name: row.name, group: row.group,
            account: account, integration: row.integration)
    }

    // MARK: Sign-in method

    @ViewBuilder private func signInSection(_ account: AccountsModel.Account) -> some View {
        Section {
            switch account.descriptor.signInCapability {
            case .backgroundCLI:
                backgroundSignIn(account)
            case .terminalCLI(let command, let instruction, let check):
                terminalSignIn(
                    account, command: command, instruction: instruction,
                    checkable: check != nil,
                    runsProgram: account.descriptor.terminalSignInCommand.isEmpty)
            case .apiKeyPage:
                keyPageSignIn(account)
            case .oauthPKCE:
                browserSignIn(account)
            }
        } header: {
            Text("Anmeldung")
        } footer: {
            if let note = Self.signInNote(account.descriptor) {
                Text(note)
            }
        }
    }

    /// OpenRouter's OAuth PKCE sign-in: AISM opens the provider's page and
    /// stores the key it issues. Offered only while no key is stored, like
    /// "Speichern"; a further instance enters its key by hand.
    @ViewBuilder private func browserSignIn(_ account: AccountsModel.Account) -> some View {
        if accounts.browserSigningIn.contains(account.id) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Anmeldung im Browser abschließen …")
                Spacer()
                SettingsButton("Abbrechen", id: "detail.cancelBrowserSignIn") {
                    accounts.cancelBrowserSignIn(account.id)
                }
            }
        } else if account.key == .none, UsageAccountCatalog.descriptor(id: account.id) != nil {
            SettingsButton("Im Browser bei \(account.descriptor.displayName) anmelden", id: "detail.browserSignIn") {
                Task { await accounts.signInWithBrowser(for: account.id) }
            }
            .disabled(!accounts.canSignInWithBrowser(account.id))
        } else if account.key == .none {
            Text("Weitere Konten melden sich mit einem eigenen Schlüssel an.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// The key-page route (ADR-021 amendment 2026-10-24, route c): the
    /// provider documents no CLI or OAuth sign-in for third parties, so
    /// "Anmelden" opens its official key page and the key goes into the
    /// field below. The same button serves a new key once one is stored.
    @ViewBuilder private func keyPageSignIn(_ account: AccountsModel.Account) -> some View {
        let kind = account.descriptor.signInCapability.keyPageKind ?? .keyPage
        LabeledContent("Anmeldung", value: Self.signInStateText(account))
        SettingsButton(
            Self.keyPageSheetLabel(
                account.descriptor.displayName, kind: kind, hasStoredKey: Self.hasStoredKey(account)),
            id: "detail.keyPageSignIn"
        ) {
            accounts.startKeyPageSignIn(account.id)
            replacesKey = Self.hasStoredKey(account)
        }
        .disabled(!accounts.canSignInWithKeyPage(account.id))
        Text(Self.keyPageCaption(kind))
            .font(.caption).foregroundStyle(.secondary)
    }

    /// The key-page route's words, honest about what opens: a key page or,
    /// where none is verified (Z.ai), the documented guide that names where
    /// the key is created.
    static func keyPageRowLabel(_ kind: UsageAccountKeyPageKind) -> String {
        switch kind {
        case .keyPage: return "Anmelden"
        case .guide: return "Anleitung öffnen"
        }
    }

    static func keyPageHelp(_ name: String, kind: UsageAccountKeyPageKind) -> String {
        switch kind {
        case .keyPage: return "Öffnet die Schlüsselseite von \(name) im Browser"
        case .guide: return "Öffnet die Anleitung von \(name) im Browser; sie nennt, wo der Schlüssel entsteht"
        }
    }

    static func keyPageSheetLabel(_ name: String, kind: UsageAccountKeyPageKind, hasStoredKey: Bool) -> String {
        switch kind {
        case .keyPage:
            return hasStoredKey ? "Neuen Schlüssel bei \(name) erstellen" : "Im Browser bei \(name) anmelden"
        case .guide:
            return "Anleitung von \(name) öffnen"
        }
    }

    static func keyPageCaption(_ kind: UsageAccountKeyPageKind) -> String {
        switch kind {
        case .keyPage:
            return "Öffnet die Schlüsselseite des Anbieters. Den dort erstellten Schlüssel unten einfügen."
        case .guide:
            return
                "Keine direkte Schlüsselseite ist verifiziert. Die Anleitung nennt, wo der Schlüssel entsteht (Plan Overview). Ihn dort erstellen und unten einfügen."
        }
    }

    /// The row's "Anmelden" opens the sheet as well where the user has to
    /// come back to it: to read the Terminal instruction, or to paste a key.
    static func signInOpensDetails(_ descriptor: UsageAccountDescriptor) -> Bool {
        switch descriptor.signInCapability {
        case .terminalCLI, .apiKeyPage: return true
        case .backgroundCLI, .oauthPKCE: return false
        }
    }

    /// The provider's CLI signs in in the background; AISM shows its page
    /// in the browser and reads the result from the CLI's own status.
    @ViewBuilder private func backgroundSignIn(_ account: AccountsModel.Account) -> some View {
        if accounts.signingIn.contains(account.id) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Anmeldung im Browser abschließen …")
                Spacer()
                SettingsButton("Abbrechen", id: "detail.cancelSignIn") {
                    accounts.cancelCLISignIn(account.id)
                }
            }
        } else {
            let canStart = accounts.canSignIn(account.id) && !accounts.signingOut.contains(account.id)
            LabeledContent("Anmeldung", value: Self.signInStateText(account))
            SettingsButton(
                account.cliSignIn.isConnected ? "Neu anmelden" : "Anmelden",
                id: "detail.signIn"
            ) {
                accounts.startCLISignIn(account.id)
            }
            .disabled(!canStart)
            if account.descriptor.consoleSignInArguments != nil {
                // Claude's API-billing variant of the same login.
                SettingsButton("Mit Console-Konto anmelden (API)", id: "detail.consoleSignIn") {
                    accounts.startCLISignIn(account.id, console: true)
                }
                .disabled(!canStart)
            }
            if account.descriptor.signOut != nil {
                if accounts.signingOut.contains(account.id) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Abmelden läuft …")
                    }
                } else if account.cliSignIn.isConnected {
                    SettingsButton(
                        "Abmelden", id: "detail.signOut",
                        kind: .presents("Abmelden bestätigen")
                    ) {
                        confirmsSignOut = true
                    }
                    .disabled(!accounts.canSignOut(account.id))
                }
            }
            if let hint = AccountsModel.signInHint(
                connected: account.cliSignIn.isConnected,
                checksCredentialFile: account.descriptor.checksCredentialFile)
            {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The client signs in only inside its own TUI: a visible Terminal runs
    /// it, the user follows the documented instruction there.
    @ViewBuilder private func terminalSignIn(
        _ account: AccountsModel.Account, command: String, instruction: String, checkable: Bool,
        runsProgram: Bool
    ) -> some View {
        LabeledContent("Anmeldung", value: Self.signInStateText(account))
        SettingsButton(runsProgram ? "Im Terminal anmelden" : "Terminal öffnen", id: "detail.terminalSignIn") {
            Task { await accounts.startTerminalSignIn(account.id) }
        }
        .disabled(!accounts.canSignIn(account.id) || accounts.signingOut.contains(account.id))
        .help(
            runsProgram
                ? "Öffnet „\(command)“ in einem Terminal-Fenster"
                : "Öffnet ein Terminal-Fenster; dort „\(instruction)“ eingeben")
        if accounts.canSignIn(account.id) {
            // The instruction in view, selectable, and for a command line a
            // copy button: `open` cannot pass it to Terminal as arguments.
            LabeledContent("Im Terminal eingeben") {
                HStack(spacing: 8) {
                    Text(instruction).monospaced().textSelection(.enabled)
                    if !runsProgram {
                        SettingsButton("Kopieren", id: "detail.copyTerminalCommand") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(instruction, forType: .string)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        if account.descriptor.signOut != nil {
            if accounts.signingOut.contains(account.id) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Abmelden läuft …")
                }
            } else if account.cliSignIn.isConnected {
                SettingsButton(
                    "Abmelden", id: "detail.signOut",
                    kind: .presents("Abmelden bestätigen")
                ) {
                    confirmsSignOut = true
                }
                .disabled(!accounts.canSignOut(account.id))
            }
        }
        Text(
            accounts.canSignIn(account.id)
                ? Self.terminalInstruction(
                    command: command, instruction: instruction, checkable: checkable,
                    runsProgram: runsProgram)
                : "Programm „\(command)“ nicht gefunden."
        )
        .font(.caption).foregroundStyle(.secondary)
    }

    /// One line per sign-in state, from the sign-in method alone: a stored
    /// key never reads as a login here.
    static func signInStateText(_ account: AccountsModel.Account) -> String {
        switch account.cliSignIn {
        case .signedIn(let plan?):
            return UsageOverviewPresenter.isAuthModeLabel(account.descriptor, plan)
                ? "Angemeldet über \(plan)" : "Angemeldet · \(plan)"
        case .signedIn(nil): return "Angemeldet"
        case .credentialFound: return "Angemeldet (lokal erkannt)"
        case .unknown: return "Wird geprüft …"
        case .signedOut: return "Nicht angemeldet"
        case .clientMissing: return "Programm nicht installiert"
        case .checkFailed: return "Status nicht ermittelbar"
        case .notCheckable: return "Anmeldung nicht prüfbar"
        case .legacyCredentialFound:
            return "Alte \(account.descriptor.displayName)-OAuth-Anmeldung erkannt"
        // The key method's states never reach the sign-in method.
        case .keyStored, .keyInaccessible: return "Nicht angemeldet"
        }
    }

    /// Stage A: Muse publishes no quota source. The sheet says where the
    /// user can read it. Body text, not a control.
    static let museQuotaExplanation =
        "Muse Code zeigt das Kontingent in der eigenen Sitzung über /usage."

    static let openCodeQuotaExplanation = UsageOverviewPresenter.openCodeNoKeyHint

    static func terminalInstruction(
        command: String, instruction: String, checkable: Bool, runsProgram: Bool = true
    ) -> String {
        let check =
            checkable
            ? "AISM prüft danach nur, ob eine Anmeldung angekommen ist."
            : "AISM erfährt nicht, ob die Anmeldung gelungen ist."
        let start =
            runsProgram
            ? "Im Terminal läuft „\(command)“. Dort anmelden: \(instruction). "
            : "AISM öffnet nur das Terminal-Fenster. Dort „\(instruction)“ eingeben. "
        return start + check
    }

    static func signInNote(_ descriptor: UsageAccountDescriptor) -> String? {
        switch descriptor.signInCapability {
        case .backgroundCLI:
            return
                "Die Anmeldung läuft über das Programm des Anbieters selbst. AISM öffnet nur dessen Anmeldeseite im Browser und liest die Zugangsdaten nie."
        case .terminalCLI:
            return "Die Anmeldung läuft im Programm des Anbieters selbst. AISM öffnet nur das Terminal und liest die Zugangsdaten nie."
        case .oauthPKCE:
            return "AISM öffnet die Anmeldeseite von OpenRouter im Browser und speichert nur den ausgegebenen Schlüssel im Schlüsselbund."
        case .apiKeyPage(_, .keyPage):
            return
                "\(descriptor.displayName) bietet keine Anmeldung per Programm oder OAuth für Dritte. AISM öffnet nur die offizielle Schlüsselseite im Browser und speichert den eingefügten Schlüssel im Schlüsselbund."
        case .apiKeyPage(_, .guide):
            return
                "\(descriptor.displayName) bietet keine Anmeldung per Programm oder OAuth für Dritte, und keine direkte Schlüsselseite ist verifiziert. AISM öffnet nur die offizielle Anleitung im Browser, die nennt, wo der Schlüssel entsteht, und speichert den eingefügten Schlüssel im Schlüsselbund."
        }
    }

    // MARK: Key method

    @ViewBuilder private func keySection(_ account: AccountsModel.Account) -> some View {
        Section {
            if accounts.handingOverKey.contains(account.id) {
                // No cancel: the client reads the key from its stdin and ends
                // on its own.
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Schlüssel wird an \(Self.clientName(account)) übergeben …")
                }
            } else if Self.hasStoredKey(account) && !replacesKey {
                storedKey(account)
            } else {
                keyField(account)
            }
        } header: {
            Text("API-Schlüssel")
        } footer: {
            Text(Self.keyNote(account.descriptor) + " " + Self.keyPerAccountNote)
        }
    }

    @ViewBuilder private func storedKey(_ account: AccountsModel.Account) -> some View {
        // A stored key is a state, not an empty field. Nothing is read back
        // from the Keychain: the bullets are fixed.
        LabeledContent(account.key == .readFailed ? "API-Schlüssel" : "Schlüssel gespeichert") {
            Text(Self.maskedKey).font(.body.monospaced()).foregroundStyle(.secondary)
                .accessibilityLabel("verborgen")
        }
        Text(Self.keyStateText(account)).font(.caption).foregroundStyle(.secondary)
        HStack {
            if account.key == .inaccessible {
                SettingsButton("Zugriff erlauben …", id: "detail.authorizeKey") {
                    Task { await accounts.authorizeKeychainAccess(for: account.id) }
                }
            }
            if accounts.canHandKeyToClient(account.id) {
                SettingsButton(
                    "Schlüssel an \(Self.clientName(account)) übergeben",
                    id: "detail.handKeyToClient",
                    kind: .presents("Übergabe bestätigen")
                ) {
                    confirmsKeyHandOver = true
                }
            }
            Spacer()
            SettingsButton(
                "Entfernen", id: "detail.removeKey", role: .destructive,
                kind: .presents("Schlüssel entfernen")
            ) { confirmsRemoval = true }
            SettingsButton("Ersetzen", id: "detail.replaceKey") { replacesKey = true }
        }
    }

    @ViewBuilder private func keyField(_ account: AccountsModel.Account) -> some View {
        SecureField(
            "API-Schlüssel", text: $keyText,
            prompt: Text(replacesKey ? "Neuen Schlüssel einfügen" : "Schlüssel einfügen"))
        HStack {
            // A key-page row opens its page from the sign-in section above.
            if account.descriptor.signInCapability.route != .apiKeyPage,
                let url = account.descriptor.keyPageURL
            {
                SettingsLink(
                    "Schlüssel beim Anbieter erstellen", id: "detail.keyPage",
                    destination: url,
                    willOpen: { accounts.willOpenBrowserLink() })
            }
            Spacer()
            if replacesKey && Self.hasStoredKey(account) {
                SettingsButton("Abbrechen", id: "detail.cancelReplaceKey") {
                    keyText = ""
                    replacesKey = false
                }
            }
            SettingsButton("Speichern", id: "detail.saveKey") {
                let key = keyText
                keyText = ""
                replacesKey = false
                Task { _ = await accounts.saveAPIKey(key, for: account.id) }
            }
            .disabled(AccountKeyValidation.normalized(keyText) == nil)
        }
    }

    /// A key item exists, readable or not: an unreadable key is still a
    /// stored key, never an empty field (plan P2).
    static func hasStoredKey(_ account: AccountsModel.Account) -> Bool {
        account.key == .stored || account.key == .inaccessible || account.key == .readFailed
    }

    /// What the stored key is worth: verified only by a documented balance
    /// endpoint that accepted it. A key that is only stored or handed to
    /// the client never reads as checked (ADR-021 A1).
    static func keyStateText(_ account: AccountsModel.Account) -> String {
        switch account.key {
        case .inaccessible: return "Zugriff nicht erlaubt"
        case .readFailed: return "Schlüsselbund konnte nicht gelesen werden"
        case .none: return "Kein Schlüssel gespeichert"
        case .stored: break
        }
        switch account.descriptor.keyCapability {
        case .storedOnly:
            return "Gespeichert, nicht geprüft: \(account.descriptor.displayName) stellt keine Prüfung bereit."
        case .handedToClient(let command, _):
            return "Gespeichert, nicht geprüft. Ob \(command) den Schlüssel nutzt, zeigt die Anmeldung oben."
        case .verifiedBy:
            switch account.quota {
            case .current: return "Geprüft: \(account.descriptor.displayName) hat den Schlüssel angenommen."
            case .unauthorized: return "Abgelehnt: \(account.descriptor.displayName) hat den Schlüssel nicht angenommen."
            case .forbidden:
                return account.descriptor.quotaSource == .openCodeGoUsage
                    ? "Mit diesem Schlüssel kannst du kein Go-Kontingent abrufen."
                    : "Ohne Berechtigung: \(account.descriptor.displayName) verweigert diesen Abruf."
            case .loading: return "Wird geprüft …"
            // The wording `AccountsModel.saveAPIKey` uses for the same outcome.
            case .failed: return "Gespeichert. Abruf fehlgeschlagen."
            case .unavailable: return "Gespeichert. Kontingent derzeit nicht verfügbar."
            case .notConnected, .notProvided, .noRecentValue:
                return "Gespeichert, noch nicht geprüft."
            }
        }
    }

    /// The client that takes the key on stdin, by its executable name.
    static func clientName(_ account: AccountsModel.Account?) -> String {
        if case .handedToClient(let command, _)? = account?.descriptor.keyCapability { return command }
        return account?.descriptor.displayName ?? ""
    }

    /// Said before the hand-over (ADR-021 A1): it replaces the client's own
    /// sign-in of that installation.
    static func handOverDisclosure(_ account: AccountsModel.Account?) -> String {
        let client = clientName(account)
        return
            "\(client) meldet sich mit dem gespeicherten Schlüssel an und ersetzt damit die ChatGPT-Anmeldung dieser \(client)-Installation. Der Schlüssel geht nur an \(client) auf diesem Mac."
    }

    /// The organization method (ADR-021 amendment 2026-10-08): a second,
    /// optional key per account that reads whole-organization figures. It
    /// sits behind its own button, names what the key can do before the
    /// field opens, and never counts as the account's sign-in.
    @ViewBuilder private func organizationSection(
        _ account: AccountsModel.Account, source: UsageAccountOrganizationSource
    ) -> some View {
        let provider =
            UsageOverviewPresenter.organizationProviderName(account.descriptor)
            ?? account.descriptor.displayName
        if account.organization == nil && !editsOrganizationKey {
            // Collapsed: one row, so the sheet still fits the smallest
            // settings window. The explanation comes with the form.
            Section {
                LabeledContent("Organisation") {
                    SettingsButton("Admin-Schlüssel hinterlegen …", id: "detail.organization.add") {
                        editsOrganizationKey = true
                    }
                }
            }
        } else {
            organizationDetails(account, source: source, provider: provider)
        }
    }

    @ViewBuilder private func organizationDetails(
        _ account: AccountsModel.Account, source: UsageAccountOrganizationSource, provider: String
    ) -> some View {
        Section {
            if account.organization != nil && !editsOrganizationKey {
                LabeledContent("Admin-Schlüssel gespeichert") {
                    Text(Self.maskedKey).font(.body.monospaced()).foregroundStyle(.secondary)
                        .accessibilityLabel("verborgen")
                }
                if let text = currentRow.organizationText {
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if account.organization == .inaccessible {
                        SettingsButton("Zugriff erlauben …", id: "detail.organization.authorize") {
                            Task { await accounts.authorizeKeychainAccess(for: account.id) }
                        }
                    }
                    Spacer()
                    SettingsButton(
                        "Entfernen", id: "detail.organization.remove", role: .destructive,
                        kind: .presents("Admin-Schlüssel entfernen")
                    ) {
                        confirmsOrganizationRemoval = true
                    }
                    SettingsButton("Ersetzen", id: "detail.organization.replace") {
                        editsOrganizationKey = true
                    }
                }
            } else {
                Text(Self.organizationDisclosure(provider: provider))
                    .font(.callout)
                    .accessibilityIdentifier("detail.organization.disclosure")
                SecureField(
                    "Admin- oder Management-Schlüssel", text: $organizationKeyText,
                    prompt: Text("Schlüssel einfügen"))
                if source.needsTeamID {
                    TextField(
                        "Team-ID", text: $organizationTeamText,
                        prompt: Text("Team-ID aus der xAI-Konsole")
                    )
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    Text(Self.teamIDNote).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if let url = Self.organizationKeyPage[account.descriptor.id] {
                        SettingsLink(
                            "Admin-Schlüssel beim Anbieter anlegen",
                            id: "detail.organization.keyPage", destination: url,
                            willOpen: { accounts.willOpenBrowserLink() })
                    }
                    Spacer()
                    SettingsButton("Abbrechen", id: "detail.organization.cancel") {
                        organizationKeyText = ""
                        organizationTeamText = ""
                        editsOrganizationKey = false
                    }
                    SettingsButton("Speichern", id: "detail.organization.save") {
                        let key = organizationKeyText
                        let team = organizationTeamText
                        organizationKeyText = ""
                        organizationTeamText = ""
                        editsOrganizationKey = false
                        Task {
                            _ = await accounts.saveOrganizationKey(
                                key, teamID: source.needsTeamID ? team : nil, for: account.id)
                        }
                    }
                    .disabled(
                        !Self.canSaveOrganizationKey(
                            organizationKeyText, teamID: organizationTeamText, source: source))
                }
            }
        } header: {
            Text("Organisation")
        } footer: {
            Text(Self.organizationNote(provider: provider, source: source))
        }
    }

    /// The pages where an organization admin or owner creates the key
    /// (checked 2026-10-08). AISM opens them in the browser and never
    /// requests them.
    static let organizationKeyPage: [String: URL] = [
        "claude": URL(string: "https://platform.claude.com/settings/admin-keys")!,
        "codex": URL(string: "https://platform.openai.com/settings/organization/admin-keys")!,
        "openrouter": URL(string: "https://openrouter.ai/settings/management-keys")!,
        "grok": URL(string: "https://console.x.ai")!,
        "cursor": URL(string: "https://cursor.com/settings")!,
    ]

    /// What the key can do, said before it is saved (ADR-021 amendment
    /// 2026-10-08, §7).
    static func organizationDisclosure(provider: String) -> String {
        "Ein Admin- oder Management-Schlüssel kann in deiner Organisation Schlüssel anlegen und Mitglieder verwalten. AISM sendet ihn nur an \(provider), um die Kosten der Organisation zu lesen, und speichert ihn nur im macOS-Schlüsselbund. Lege ihn beim Anbieter mit Ablaufdatum an."
    }

    /// The xAI team id is a path segment of the documented balance URL.
    static let teamIDNote = "Die Team-ID steht in der xAI-Konsole. Erlaubt sind 1 bis 64 Zeichen aus Buchstaben, Ziffern, „_“ und „-“."

    static func organizationNote(provider: String, source: UsageAccountOrganizationSource) -> String {
        let figure: String
        switch source {
        case .anthropicCostReport, .openAICosts: figure = "die API-Kosten der gesamten Organisation im laufenden Monat"
        case .openRouterCredits: figure = "das gekaufte und genutzte Guthaben des gesamten Kontos"
        case .xaiPrepaidBalance: figure = "das Prepaid-Guthaben des gesamten Teams"
        case .cursorTeamSpend: figure = "die Team-Ausgaben im laufenden Abrechnungszeitraum"
        }
        return
            "Optional. Zeigt in der Nutzungsübersicht \(figure), wie \(provider) sie meldet. Das ist keine Anmeldung und ersetzt nicht dein eigenes Limit."
    }

    static func canSaveOrganizationKey(
        _ key: String, teamID: String, source: UsageAccountOrganizationSource
    ) -> Bool {
        guard AccountKeyValidation.normalized(key) != nil else { return false }
        return !source.needsTeamID || AccountTeamIDValidation.normalized(teamID) != nil
    }

    /// Fixed placeholder for a stored key. Its length says nothing about the key.
    static let maskedKey = String(repeating: "\u{2022}", count: 12)

    /// One key item per account next to its sign-in (ADR-021 A1): a second
    /// key overwrites the first.
    static let keyPerAccountNote = "Ein Schlüssel pro Konto, unabhängig von der Anmeldung. Ersetzen überschreibt den gespeicherten."

    /// Exactly what happens with the key (ADR-021), by its capability: sent
    /// only to the documented quota endpoint, handed to the client only on
    /// the user's confirmed hand-over, otherwise only stored.
    static func keyNote(_ descriptor: UsageAccountDescriptor) -> String {
        switch descriptor.keyCapability {
        case .verifiedBy:
            return
                "Nur im macOS-Schlüsselbund gespeichert und nur an \(descriptor.displayName) gesendet, um dein Kontingent abzufragen, wenn du die Nutzungslimits oder Einstellungen öffnest."
        case .handedToClient(let command, _):
            return
                "Im macOS-Schlüsselbund gespeichert und nie ins Netz gesendet. Nur wenn du die Übergabe bestätigst, erhält „\(command)“ ihn auf diesem Mac."
        case .storedOnly:
            let stored = "Nur im macOS-Schlüsselbund gespeichert und nie gesendet"
            // Only a row without any quota source may say there is no limit;
            // Claude's limit arrives through Claude Code (plan F2, S-09).
            switch descriptor.quotaSource {
            case .none:
                return "\(stored): \(descriptor.displayName) stellt kein Nutzungslimit bereit."
            case .claudeStatusLine:
                return "\(stored). Das Nutzungslimit kommt über Claude Code."
            case .codexRollout:
                return "\(stored). Das Nutzungslimit kommt über Codex."
            case .antigravityStatusLine:
                return "\(stored). Das Nutzungslimit kommt über Antigravity."
            case .museUsage:
                return "\(stored). Das Nutzungslimit kommt über Muse."
            case .openRouterKey, .deepSeekBalance, .moonshotBalance, .openCodeGoUsage:
                return "\(stored)."
            }
        }
    }

    // MARK: Further account instances (plan P8b)

    /// Single-quotes a path for a shell line the user pastes into Terminal:
    /// managed roots sit under `Application Support`, which holds a space.
    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @ViewBuilder private func instancesSection(_ account: AccountsModel.Account) -> some View {
        Section {
            if !account.instance.isFirst {
                if let rootPath = account.rootPath,
                    let variable = account.descriptor.instanceSupport.rootVariable
                {
                    LabeledContent("Kontoverzeichnis") {
                        Text(rootPath)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    if let command = account.descriptor.signInCapability.command {
                        LabeledContent("Start im Terminal") {
                            Text("\(variable)=\(Self.shellQuoted(rootPath)) \(command)")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    Spacer()
                    SettingsButton(
                        "Konto entfernen …", id: "detail.instances.remove",
                        role: .destructive, kind: .presents("Konto entfernen")
                    ) {
                        confirmsInstanceRemoval = true
                    }
                }
            } else if addsInstance {
                TextField(
                    "Bezeichnung", text: $newInstanceLabel,
                    prompt: Text("z. B. Arbeit oder Team"))
                HStack {
                    Spacer()
                    SettingsButton("Abbrechen", id: "detail.instances.cancel") {
                        newInstanceLabel = ""
                        addsInstance = false
                    }
                    SettingsButton("Hinzufügen", id: "detail.instances.save") {
                        let label = newInstanceLabel
                        newInstanceLabel = ""
                        addsInstance = false
                        _ = accounts.addAccountInstance(provider: account.descriptor.id, label: label)
                    }
                    .disabled(AccountInstanceRecord.sanitizedLabel(newInstanceLabel) == nil)
                }
            } else {
                LabeledContent("Weitere Konten") {
                    SettingsButton("Weiteres Konto hinzufügen …", id: "detail.instances.add") {
                        addsInstance = true
                    }
                }
            }
        } header: {
            Text("Konten")
        } footer: {
            if case .signInRoot(let variable, _) = account.descriptor.instanceSupport {
                Text(
                    "Jedes weitere Konto bekommt ein eigenes Verzeichnis über \(variable) und eigene Schlüsselbund-Einträge."
                )
            } else {
                Text("Jedes weitere Konto speichert einen eigenen API-Schlüssel im macOS-Schlüsselbund.")
            }
        }
    }
}

// MARK: - Berechtigungen

struct PermissionsSettingsPage: View {
    @ObservedObject var ax: AXSettingsModel
    @ObservedObject var screenRecording: ScreenRecordingSettingsModel
    @ObservedObject var loginStart: LoginStartModel
    let actions: SettingsActions

    var body: some View {
        Form {
            PermissionSection(
                title: "Bedienungshilfen",
                status: axStatus,
                purpose: "Springt beim Klick auf eine Session in das richtige Fenster.",
                never: "Liest keine Fensterinhalte und tippt nichts."
            ) {
                if ax.state != .granted {
                    SettingsButton(
                        "Erlauben", id: "permissions.requestAccessibility",
                        action: actions.requestAccessibility)
                }
                SettingsButton(
                    "Systemeinstellungen öffnen", id: "permissions.openAccessibility",
                    action: actions.openAccessibilitySettings)
            }
            PermissionSection(
                title: "Bildschirmaufnahme",
                status: screenRecording.isGranted ? .granted : .missing,
                purpose:
                    "Findet das richtige Fenster bei Editoren der VS-Code-Familie, die ihren Projektordner nur im Fenstertitel zeigen.",
                never: "Erstellt und speichert keine Aufnahmen; liest nur Fenstertitel.",
                note: screenRecording.isGranted
                    ? nil
                    : "macOS übernimmt eine neu erteilte Freigabe erst nach einem Neustart von AISM."
            ) {
                if !screenRecording.isGranted {
                    SettingsButton(
                        "Erlauben", id: "permissions.requestScreenRecording",
                        action: actions.requestScreenRecording)
                }
                SettingsButton(
                    "Systemeinstellungen öffnen", id: "permissions.openScreenRecording",
                    action: actions.openScreenRecordingSettings)
            }
            // No live status: asking macOS for it would need the Apple-events
            // entitlement this app does not hold, and a wrong "nicht erteilt"
            // is worse than an honest "beim ersten Sprung".
            PermissionSection(
                title: "Automation (Terminal)",
                status: .askedOnUse,
                purpose: "Wählt beim Sprung den richtigen Tab im Terminal aus.",
                never: "Sendet keine Eingaben an Terminal."
            ) {
                SettingsButton(
                    "Systemeinstellungen öffnen", id: "permissions.openAutomation",
                    action: actions.openAutomationSettings)
            }
            PermissionSection(
                title: "Anmeldeobjekt",
                status: loginStatus,
                purpose: "Startet AISM, wenn du dich am Mac anmeldest.",
                never: "Startet sonst nichts im Hintergrund."
            ) {
                SettingsButton(
                    "Systemeinstellungen öffnen", id: "permissions.openLoginItems",
                    action: actions.openLoginItemSettings)
            }
        }
        .glassForm()
        .onAppear {
            ax.poll()
            screenRecording.refresh()
        }
    }

    private var axStatus: PermissionStatus {
        switch ax.state {
        case .granted: return .granted
        case .denied: return .missing
        case .unknown: return .checking
        }
    }

    private var loginStatus: PermissionStatus {
        switch loginStart.state {
        case .enabled: return .granted
        case .requiresApproval: return .missing
        case .disabled: return .off
        case .notSupported: return .unavailable
        }
    }
}

enum PermissionStatus {
    case granted, missing, checking, askedOnUse, off, unavailable

    var text: String {
        switch self {
        case .granted: return "Erteilt"
        case .missing: return "Nicht erteilt"
        case .checking: return "Wird geprüft …"
        case .askedOnUse: return "Wird beim ersten Sprung von macOS angefragt"
        case .off: return "Aus"
        case .unavailable: return "Nicht verfügbar"
        }
    }

    var symbol: String {
        switch self {
        case .granted: return "checkmark.circle.fill"
        case .missing: return "exclamationmark.circle.fill"
        case .checking, .askedOnUse: return "clock"
        case .off, .unavailable: return "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .granted: return WindowPalette.affirmative
        case .missing: return .orange
        default: return .secondary
        }
    }
}

/// One macOS permission: live status, what it is for, what AISM never does
/// with it, and the actions that change it.
struct PermissionSection<Actions: View>: View {
    let title: String
    let status: PermissionStatus
    let purpose: String
    let never: String
    var note: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        Section {
            LabeledContent(title) {
                Label(status.text, systemImage: status.symbol)
                    .foregroundStyle(status.tint)
            }
            LabeledContent("Wofür", value: purpose)
            LabeledContent("Was AISM nie tut", value: never)
            HStack {
                Spacer()
                actions
            }
        } footer: {
            if let note { Text(note) }
        }
    }
}

// MARK: - Datenschutz

struct PrivacySettingsPage: View {
    /// The shipped privacy text minus its H1. Looked up at the bundle root:
    /// `.process("Resources")` flattens subdirectories, and the old
    /// `subdirectory: "Legal"` lookup never matched in any build.
    static let privacyDetails: AttributedString? = {
        guard let bundle = L10n.resourceBundle,
            let url = bundle.url(forResource: "Datenschutzinformationen", withExtension: "md")
                ?? bundle.url(
                    forResource: "Datenschutzinformationen", withExtension: "md",
                    subdirectory: "Legal"),
            let raw = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        let withoutHeading = raw.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("# ") }
            .joined(separator: "\n")
        return try? AttributedString(
            markdown: withoutHeading,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }()

    @ObservedObject var model: SettingsModel
    let stateURL: URL
    let actions: SettingsActions
    @State private var confirmsDeletion = false
    @State private var confirmsRemoval = false
    @State private var deleting = false
    @State private var feedback: String?
    @State private var stateInfo = StateFileInfo(size: nil, modified: nil)

    var body: some View {
        Form {
            Section {
                PrivacyFact(
                    symbol: "eye", title: "Was AISM sieht",
                    text: "Welches KI-Tool läuft, ob es arbeitet, wartet oder fertig ist, den Projektordner und welches Fenster dazugehört."
                )
                PrivacyFact(
                    symbol: "eye.slash", title: "Was AISM nie sieht oder speichert",
                    text: "Prompts, Antworten, Benachrichtigungstexte, vollständige Fenstertitel und die Zugangsdaten anderer Programme.")
                PrivacyFact(
                    symbol: "internaldrive", title: "Wo es bleibt",
                    text: L10n.text(
                        "settings.info.summary",
                        default:
                            "Sessionstatus wird ausschließlich auf diesem Mac verarbeitet. Keine Telemetrie, kein AISM-Konto, kein Cloud-Abgleich."
                    ))
                PrivacyFact(
                    symbol: "network", title: "Was ins Internet geht",
                    text: L10n.text(
                        "settings.info.providerPending",
                        default:
                            "Ins Internet geht AISM nur in diesen Fällen: Hast du für DeepSeek, Kimi, OpenCode oder OpenRouter einen API-Schlüssel hinterlegt, fragt AISM dort dein Kontingent ab, solange die Nutzungslimits oder die Anbieter-Einstellungen geöffnet sind. Hast du für Anthropic, OpenAI, OpenRouter, xAI oder Cursor einen Admin-Schlüssel hinterlegt, fragt AISM dort in denselben Momenten die Kosten oder das Guthaben deiner Organisation ab. Bei der Anmeldung bei OpenRouter tauscht AISM einmal den Anmeldecode bei OpenRouter gegen einen API-Schlüssel. Klickst du manuell auf „Nach Updates suchen …“, lädt AISM einmalig die signierte Versionsdatei von aisessionmonitor.yannik-h-huber.de ohne Kennungen oder Telemetrie. Die übrigen Anmeldungen laufen in deinem Browser oder im Programm des Anbieters, die Limits von Claude Code und Codex fragen diese Programme mit ihrer eigenen Anmeldung ab. Prompts und Antworten werden nie gesendet."
                    ))
            } header: {
                Text("Kurz gesagt")
            }

            Section {
                LabeledContent("Speicherort") {
                    Text(stateURL.deletingLastPathComponent().path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(stateURL.path)
                }
                LabeledContent("Größe", value: stateInfo.sizeText)
                LabeledContent("Zuletzt geändert", value: stateInfo.modifiedText)
                HStack {
                    SettingsButton("Im Finder zeigen", id: "privacy.revealInFinder") {
                        actions.revealInFinder(stateURL)
                    }
                    Spacer()
                    if deleting { ProgressView().controlSize(.small) }
                    SettingsButton(
                        L10n.text("settings.data.delete", default: "Sessiondaten löschen …"),
                        id: "privacy.deleteSessionData", role: .destructive,
                        kind: .presents("Löschen bestätigen")
                    ) { confirmsDeletion = true }
                    .disabled(deleting)
                }
            } header: {
                Text(L10n.text("settings.data.title", default: "Lokale Sessiondaten"))
            } footer: {
                Text(
                    feedback
                        ?? L10n.text(
                            "settings.data.description",
                            default:
                                "Löscht Status, Sessionkennungen, Projektpfade und Verlauf aus dem lokalen State. Hooks und Einstellungen bleiben erhalten."
                        ))
            }

            // Leaving is not a repair: whoever wants AISM out of their AI
            // tools must be able to do it here, and see if anything stayed.
            Section {
                if let paused = model.integrationPausedText {
                    Text(paused).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        SettingsButton("Wieder einbinden", id: "privacy.reintegrate") {
                            model.installHooks()
                        }
                    }
                } else {
                    HStack {
                        Text("AISM ist in deinen KI-Tools eingebunden.")
                        Spacer()
                        SettingsButton(
                            "Aus allen KI-Tools entfernen …", id: "privacy.removeFromTools",
                            role: .destructive, kind: .presents("Entfernen bestätigen")
                        ) {
                            confirmsRemoval = true
                        }
                    }
                }
            } header: {
                Text("Einbindung in KI-Tools")
            } footer: {
                switch model.actionResult {
                case .none:
                    Text("Entfernt nur die Einträge, die AISM selbst angelegt hat. Vorher wird jeweils eine Sicherung angelegt.")
                case .success(let text): Text(text)
                case .failure(let text): Text(text).foregroundStyle(.red)
                }
            }

            Section("Datenschutzinformationen") {
                if let details = Self.privacyDetails {
                    Text(details).textSelection(.enabled)
                } else {
                    Text(
                        "Die Datenschutzinformationen konnten in dieser Installation nicht geladen werden. Es gilt unverändert: alle Verarbeitung bleibt lokal, es gibt keine Telemetrie und keinen Cloud-Abgleich."
                    )
                }
            }
        }
        .glassForm()
        .onAppear { stateInfo = StateFileInfo.read(stateURL) }
        .alert(SettingsModel.removalConfirmationTitle, isPresented: $confirmsRemoval) {
            Button("Abbrechen", role: .cancel) {}
            Button("Entfernen", role: .destructive) { model.removeHooks() }
        } message: {
            Text(SettingsModel.removalConfirmationMessage)
        }
        .alert(
            L10n.text("settings.data.confirm.title", default: "Alle lokalen Sessiondaten löschen?"),
            isPresented: $confirmsDeletion
        ) {
            Button(L10n.text("settings.data.confirm.cancel", default: "Abbrechen"), role: .cancel) {}
            Button(
                L10n.text("settings.data.confirm.delete", default: "Daten löschen"),
                role: .destructive
            ) {
                deleting = true
                Task {
                    let success = await actions.clearSessionData()
                    deleting = false
                    stateInfo = StateFileInfo.read(stateURL)
                    feedback =
                        success
                        ? L10n.text("settings.data.deleted", default: "Lokale Sessiondaten wurden gelöscht.")
                        : L10n.text(
                            "settings.data.failed",
                            default: "Löschen fehlgeschlagen. Der bisherige State wurde beibehalten.")
                }
            }
        } message: {
            Text(
                L10n.text(
                    "settings.data.confirm.message",
                    default: "Dieser Schritt kann nicht rückgängig gemacht werden. Hooks, Hotkey und App-Einstellungen bleiben unverändert."
                ))
        }
    }
}

struct PrivacyFact: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Size and age of the local state file, read when the page opens.
struct StateFileInfo: Equatable {
    var size: Int64?
    var modified: Date?

    static func read(_ url: URL) -> StateFileInfo {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return StateFileInfo(
            size: (attributes?[.size] as? NSNumber)?.int64Value,
            modified: attributes?[.modificationDate] as? Date)
    }

    var sizeText: String {
        guard let size else { return "Noch keine Daten" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var modifiedText: String {
        guard let modified else { return "–" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: modified)
    }
}

// MARK: - Über AISM

struct AboutSettingsPage: View {
    let product: ProductIdentity
    let actions: SettingsActions

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(product.displayName).font(.title.bold())
                        Text("AI Session Monitor").foregroundStyle(.secondary)
                        Text("Version \(product.version) (\(product.build))")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("Details") {
                LabeledContent("Kanal", value: product.releaseChannel)
                LabeledContent("Quellstand") {
                    HStack(spacing: 6) {
                        Text(product.sourceDescription)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                        SettingsButton(
                            "Quellstand kopieren", id: "about.copyRevision",
                            systemImage: "doc.on.doc"
                        ) {
                            actions.copyToPasteboard(product.sourceDescription)
                        }
                    }
                }
                LabeledContent("Bundle-ID") {
                    Text(product.bundleIdentifier)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            }

            Section {
                HStack {
                    SettingsButton(
                        "Nach Updates suchen …", id: "about.checkForUpdates",
                        action: actions.checkForUpdates)
                    Spacer()
                    SettingsButton(
                        "Einführung erneut ansehen", id: "about.openOnboarding",
                        action: actions.openOnboarding)
                    SettingsButton(
                        L10n.text("settings.info.support", default: "Support öffnen"),
                        id: "about.openSupport", action: actions.openSupport)
                }
            }
        }
        .glassForm()
    }
}
