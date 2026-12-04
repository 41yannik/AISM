import AppKit
import UIModel

/// Owns the compact rail's hover truth and the detail card it drives.
///
/// `PanelController` supplies the live rail geometry and model state through
/// `Environment` closures and forwards AppKit events; the coordinator decides
/// which row owns hover and when the card is presented, refreshed or hidden.
/// Keeping this out of `PanelController` lets the composed path (tracking
/// views, coordinator, detail window) run in a test without an `AppModel`.
///
/// Every presentation reads the rail frame afresh. Nothing here or in
/// `SessionInfoWindow` remembers where the rail was (B13 mechanism 1).
@MainActor
final class HoverCardCoordinator {
    struct Environment {
        /// Current rail frame in screen coordinates. Read at every
        /// presentation; the coordinator never stores it.
        var railFrame: () -> NSRect
        var rows: () -> [SessionRowModel]
        var presentationMode: () -> PanelPresentationMode
        var isPanelShown: () -> Bool
        var overlayBlocksCard: () -> Bool
        /// True while the rail is inside an animated `setFrame`. The card is
        /// not presented against an intermediate frame; presentation waits
        /// for `railFrameDidChange` (B13 mechanism 2).
        var isRailAnimating: () -> Bool
        /// Screen frame of the hovered dot, by tracking-view identity. Read at
        /// every presentation so a moved or scrolled rail keeps the card on
        /// its dot. nil falls back to the rail's left edge.
        var anchorFrame: (HoverSourceID) -> NSRect? = { id in MainActor.assumeIsolated { HoverAnchorRegistry.shared.screenFrame(of: id) } }
    }

    let infoWindow: SessionInfoWindow
    private let environment: Environment
    /// Presentation requested while the rail was animating.
    private var presentationDeferred = false
    private var lastExitedOwnership: HoverOwnership?
    private var cardHovered = false

    /// The only hover truth: row plus the exact tracking-view instance that
    /// claimed it. The row ID is mirrored into `PanelChromeModel` for the
    /// SwiftUI highlight through `onHoveredRowIDChanged`.
    private(set) var ownership: HoverOwnership? {
        didSet {
            if oldValue?.rowID != ownership?.rowID { onHoveredRowIDChanged?(ownership?.rowID) }
        }
    }
    var hoveredRowID: String? { ownership?.rowID }
    var onHoveredRowIDChanged: ((String?) -> Void)?

    init(environment: Environment, infoWindow: SessionInfoWindow? = nil) {
        self.environment = environment
        self.infoWindow = infoWindow ?? SessionInfoWindow()
        self.infoWindow.onHoverChanged = { [weak self] inside in self?.handleCardHover(isInside: inside) }
    }

    func handleHover(row: SessionRowModel, sourceID: HoverSourceID, isInside: Bool) {
        guard PanelHoverPolicy.showsHoverCards(environment.presentationMode()),
            environment.isPanelShown()
        else {
            clear()
            return
        }

        if isInside {
            cardHovered = false
            lastExitedOwnership = nil
        } else if cardHovered {
            // AppKit may deliver the row exit after the adjacent card enter.
            return
        }
        let event: HoverOwnershipEvent =
            isInside
            ? .entered(rowID: row.id, sourceID: sourceID)
            : .exited(rowID: row.id, sourceID: sourceID)
        let previous = ownership
        ownership = PanelHoverOwnershipReducer.reduce(previous, event)

        guard let ownership, ownership.rowID == row.id else {
            if previous != nil, ownership == nil {
                lastExitedOwnership = previous
                presentationDeferred = false
                infoWindow.hide()
            }
            // A stale exit from an overlapping neighbor or from a replaced
            // view of the same row must not hide the current owner.
            return
        }
        // This enter is the current truth; a hide scheduled by an earlier
        // exit describes a state that no longer exists.
        infoWindow.cancelPendingHide()
        presentOwner(trigger: "hoverEnter")
    }

    /// The card is an interactive continuation of its row. Only a still-visible
    /// card may reclaim the owner during the short crossing grace period.
    func handleCardHover(isInside: Bool) {
        if isInside {
            guard infoWindow.isShowing, environment.isPanelShown(),
                PanelHoverPolicy.showsHoverCards(environment.presentationMode()),
                !environment.overlayBlocksCard(),
                let owner = ownership ?? lastExitedOwnership,
                environment.rows().contains(where: { $0.id == owner.rowID })
            else { return }
            ownership = owner
            lastExitedOwnership = nil
            cardHovered = true
            infoWindow.cancelPendingHide()
        } else if cardHovered {
            cardHovered = false
            lastExitedOwnership = ownership
            ownership = nil
            infoWindow.hide()
        }
    }

    /// Re-present the owner's card from the latest rows and the live rail
    /// frame. Covers the one-second refresh, overlay changes, and rail moves.
    func refresh(trigger: String = "rowsRefresh") {
        guard environment.isPanelShown(),
            PanelHoverPolicy.showsHoverCards(environment.presentationMode())
        else { return }
        guard ownership != nil else { return }
        let rows = environment.rows()
        let retained = PanelHoverOwnershipReducer.retained(
            ownership, availableRowIDs: Set(rows.map(\.id)))
        guard retained != nil else {
            // Removing a hovered row can tear down its tracking view without
            // an AppKit exit. Clear both ownership and the old card directly.
            clear()
            return
        }
        presentOwner(trigger: trigger)
    }

    /// The rail moved, resized, finished an animated frame change or its
    /// screen parameters changed.
    func railFrameDidChange(trigger: String) {
        refresh(trigger: trigger)
    }

    func clear() {
        cardHovered = false
        lastExitedOwnership = nil
        presentationDeferred = false
        ownership = PanelHoverOwnershipReducer.reduce(ownership, .clear)
        infoWindow.hide(after: 0)
    }

    func close() {
        cardHovered = false
        lastExitedOwnership = nil
        presentationDeferred = false
        ownership = PanelHoverOwnershipReducer.reduce(ownership, .clear)
        infoWindow.close()
    }

    private func presentOwner(trigger: String) {
        guard let ownership,
            let row = environment.rows().first(where: { $0.id == ownership.rowID })
        else { return }
        if environment.overlayBlocksCard() {
            // A pointer over the card has no row tracking view to deliver an
            // exit after an overlay hides that card. Drop that ownership now.
            if cardHovered {
                cardHovered = false
                lastExitedOwnership = nil
                self.ownership = nil
            }
            presentationDeferred = false
            infoWindow.hide(after: 0)
            return
        }
        if environment.isRailAnimating() {
            // Nothing is shown against an intermediate frame. A card that is
            // already open stays open (its pending hide was cancelled by the
            // enter) and the owner's card is presented against the final
            // frame from `railFrameDidChange`.
            presentationDeferred = true
            return
        }
        presentationDeferred = false
        let rail = environment.railFrame()
        infoWindow.present(
            title: row.name,
            detail: row.detail,
            usage: row.usage,
            signalState: row.signalState,
            railFrame: rail,
            anchorX: environment.anchorFrame(ownership.sourceID)?.midX,
            trigger: trigger, sessionID: row.id)
    }
}
