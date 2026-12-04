import SwiftUI
import AppCore
import UIModel

/// Everything the settings pages can ask the app to do. One value instead of
/// a dozen closure parameters on every page.
struct SettingsActions {
    var requestAccessibility: () -> Void = {}
    var openAccessibilitySettings: () -> Void = {}
    var requestScreenRecording: () -> Void = {}
    var openScreenRecordingSettings: () -> Void = {}
    var openAutomationSettings: () -> Void = {}
    var openLoginItemSettings: () -> Void = {}
    var revealInFinder: (URL) -> Void = { _ in }
    var copyToPasteboard: (String) -> Void = { _ in }
    var openSupport: () -> Void = {}
    var openOnboarding: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var resetPanelPosition: () -> Void = {}
    var clearSessionData: () async -> Bool = { false }
    /// Rows of "Nutzung in der Hoverkarte": Claude Code and Codex, plus every
    /// provider with a live session or a stored API key.
    var hoverUsageProviders: () -> [(id: String, displayName: String)] = {
        SettingsModel.usageCapableProviders
    }
}

/// The settings window, built like System Settings (operator decision
/// 2026-10-01): a sidebar of pages with coloured symbol tiles on the left,
/// the selected page as a grouped form on the right.
/// Dark glass like every AISM surface (operator decision 2026-10-03, which
/// replaced "follows the system appearance"): same structure as System
/// Settings, same look as the panel.
///
/// The old window drew its own tab chips. AppKit gave keyboard focus to the
/// first chip and nothing moved it, so "Allgemein" kept a focus ring while
/// another tab was selected. The native sidebar list owns selection and focus.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var accounts: AccountsModel
    @ObservedObject var loginStart: LoginStartModel
    @ObservedObject var ax: AXSettingsModel
    @ObservedObject var screenRecording: ScreenRecordingSettingsModel
    let product: ProductIdentity
    let stateURL: URL
    let actions: SettingsActions

    @State private var selection: SettingsPane?

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(SettingsPane.allCases, id: \.self, selection: $selection) { pane in
                Label {
                    Text(pane.title)
                } icon: {
                    SettingsPaneIcon(pane: pane)
                }
            }
            .listStyle(.sidebar)
            // Inside an AppKit-hosted window the column width alone is not
            // honoured (measured 2026-10-01: ~140 pt, "Berechtigungen" cut);
            // the list's own minimum width is.
            .frame(minWidth: SettingsWindowLayout.sidebarMinimumWidth)
            .navigationSplitViewColumnWidth(
                min: SettingsWindowLayout.sidebarMinimumWidth,
                ideal: SettingsWindowLayout.sidebarIdealWidth,
                max: SettingsWindowLayout.sidebarMaximumWidth
            )
            .toolbar(removing: .sidebarToggle)
        } detail: {
            page(selection ?? .general)
                .navigationTitle((selection ?? .general).title)
        }
        .frame(
            minWidth: SettingsWindowLayout.minimumWidth,
            minHeight: SettingsWindowLayout.minimumHeight
        )
        .glassWindowBackground()
        .onAppear {
            model.refresh()
            // A repeated appearance of the open window (deminiaturised, back
            // from a browser hand-off) keeps the page the user is on.
            if let pane = model.consumeRequestedPane() {
                selection = pane
            } else if selection == nil {
                selection = .general
            }
        }
        // A deep link on an already open window: the view is built once.
        .onReceive(model.$requestedPane.compactMap { $0 }) { _ in
            DispatchQueue.main.async {
                if let pane = model.consumeRequestedPane() { selection = pane }
            }
        }
    }

    @ViewBuilder private func page(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            GeneralSettingsPage(model: model, loginStart: loginStart, actions: actions)
        case .providers:
            ProvidersSettingsPage(model: model, accounts: accounts)
        case .permissions:
            PermissionsSettingsPage(
                ax: ax, screenRecording: screenRecording, loginStart: loginStart,
                actions: actions)
        case .privacy:
            PrivacySettingsPage(model: model, stateURL: stateURL, actions: actions)
        case .about:
            AboutSettingsPage(product: product, actions: actions)
        }
    }
}

/// White SF Symbol on a coloured rounded square, the System Settings idiom.
struct SettingsPaneIcon: View {
    let pane: SettingsPane

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(tint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }

    private var tint: Color { .white.opacity(GlassFill.pill) }
}
