import SwiftUI
import AppCore
import UIModel

/// Switches between compact rail, expanded board and usage overview inside
/// the same panel.
struct PanelRootView: View {
    @ObservedObject var model: AppModel
    let accounts: AccountsModel
    @ObservedObject var chrome: PanelChromeModel
    let actions: PanelActions
    let onHoverChanged: (SessionRowModel, HoverSourceID, Bool) -> Void

    var body: some View {
        Group {
            switch chrome.presentationMode {
            case .compact:
                PanelContentView(
                    model: model, chrome: chrome, actions: actions,
                    onHoverChanged: onHoverChanged)
            case .board:
                SessionBoardView(
                    snapshot: model.board,
                    emptyState: model.emptyState,
                    animates: chrome.isVisible,
                    actions: actions,
                    onCollapse: chrome.collapse,
                    onClose: chrome.hide)
            case .usage:
                UsageOverviewView(
                    accounts: accounts,
                    onCollapse: chrome.collapse,
                    onSignInSettings: actions.openProviderSettings,
                    onClose: chrome.hide)
            }
        }
        .environment(\.signalPresentation, chrome.signalPresentation)
    }
}
