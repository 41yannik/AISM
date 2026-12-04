import AppKit
import SwiftUI
import UIModel

/// Detail window shown while the pointer rests on a session.
///
/// It is a separate borderless panel rather than a SwiftUI overlay, so it can
/// extend past the rail. The rail is deliberately only as tall as one chip;
/// anything drawn inside it would be clipped, and growing the rail to fit a
/// detail block is exactly the wasted space this layout removed.
@MainActor
final class SessionInfoWindow {

    private var panel: NSPanel?
    private let scrollView = SessionInfoScrollView()
    private let document = FlippedSessionInfoDocument()
    private let visibleFrameOverride: (() -> NSRect)?
    private var sessionID: String?
    var onHoverChanged: ((Bool) -> Void)?
    /// Follows the panel's setting so the card shows the same signal as the
    /// rail entry under the pointer. Applied on the next presentation.
    var signalPresentation: SignalPresentation = .dot

    init(visibleFrame: (() -> NSRect)? = nil) {
        visibleFrameOverride = visibleFrame
        scrollView.onHoverChanged = { [weak self] inside in self?.onHoverChanged?(inside) }
    }

    var contentScrollView: NSScrollView { scrollView }
    var naturalContentSize: NSSize { document.frame.size }

    /// On screen. Sizing options are empty so neither AppKit auto layout nor
    /// SwiftUI can resize the panel behind the placement's back (B13
    /// mechanism 4: with the default `.standardBounds` the window resized
    /// itself one run-loop turn after every content change).
    private let hosting: NSHostingController<SessionInfoView> = {
        let controller = NSHostingController(
            rootView: SessionInfoView(detail: nil, title: "", signalState: .uncertain, width: 230))
        controller.sizingOptions = []
        return controller
    }()
    /// Never on screen. Measures the natural size of the content about to be
    /// shown, so a measurement can never lag the on-screen root view.
    private let measuringHost = NSHostingController(
        rootView: SessionInfoView(detail: nil, title: "", signalState: .uncertain, width: 230))
    /// Bumped by every presentation and hide. A delayed hide whose generation
    /// is no longer current is a no-op, so it can never order out a card that
    /// was presented after it was scheduled.
    private var generation = 0

    /// True when the info panel exists and is on screen (not ordered out).
    var isShowing: Bool { panel?.isVisible == true }

    /// WindowServer number of the card panel, so tests can tell it apart from
    /// a synthetic rail of the same width.
    var windowNumber: Int? { panel?.windowNumber }

    /// The card panel's own idea of its frame, for tests that compare it with
    /// the WindowServer sample.
    var reportedFrame: NSRect? { panel?.frame }

    /// Exposed so a test can pin the "window never resizes itself" contract.
    var hostingSizingOptions: NSHostingSizingOptions { hosting.sizingOptions }

    /// Presents or refreshes the card against `railFrame` in one transaction:
    /// root view, natural size, placement and final frame are applied before
    /// the panel is ordered front. Idempotent: calling it again with the same
    /// content and rail leaves the frame untouched, which is what the
    /// one-second refresh relies on.
    ///
    /// The card has a fixed width (`SessionInfoPlacement.cardWidth`) and is
    /// centred on `anchorX`, the screen X of the hovered dot, when there is
    /// one. Pointer position is deliberately irrelevant: a tall card must
    /// not jump merely because the pointer is near an edge. Nothing about the
    /// rail is stored; every call reads the live frame from the caller.
    func present(
        title: String, detail: SessionDetail, usage: SessionUsagePresentation?,
        signalState: SessionSignalState,
        railFrame: NSRect, anchorX: CGFloat? = nil,
        trigger: String = "present", sessionID: String? = nil
    ) {
        generation += 1
        let visible = visibleFrame(for: railFrame)
        let cardWidth = SessionInfoPlacement.cardWidth(visibleWidth: visible.width)
        let content = SessionInfoView(
            detail: detail, title: title, usage: usage,
            signalState: signalState, signalPresentation: signalPresentation,
            width: cardWidth)
        let size = naturalSize(of: content, width: cardWidth)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        hosting.rootView = content
        let sameSession = self.sessionID == sessionID && panel.isVisible
        let offset = sameSession ? scrollView.contentView.bounds.origin.y : 0
        self.sessionID = sessionID
        let frame = SessionInfoPlacement.frame(
            naturalSize: size, near: .zero,
            visibleFrame: visible, panelFrame: railFrame, anchorX: anchorX)
        panel.setFrame(frame, display: true)
        scrollView.frame = NSRect(origin: .zero, size: frame.size)
        document.frame = NSRect(origin: .zero, size: size)
        hosting.view.frame = document.bounds
        document.layoutSubtreeIfNeeded()
        scrollView.layoutSubtreeIfNeeded()
        scrollView.contentView.scroll(
            to: NSPoint(
                x: 0,
                y: min(max(0, offset), max(0, size.height - scrollView.contentSize.height))))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if !panel.isVisible {
            // Non-activating: never NSApp.activate; orderFrontRegardless only.
            panel.orderFrontRegardless()
        }
        trace(
            trigger: trigger, railFrame: railFrame, visibleFrame: visible,
            naturalSize: size, panel: panel)
    }

    /// Brief grace period: moving the pointer between two chips must not make
    /// the window flicker out and back in.
    ///
    /// `delay == 0` orders out immediately. A delayed hide is bound to the
    /// current generation; a `present` in the meantime makes it a no-op.
    func hide(after delay: TimeInterval = 0.12) {
        generation += 1
        if delay <= 0 {
            panel?.orderOut(nil)
            return
        }
        let scheduled = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == scheduled else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    /// Invalidates a scheduled delayed hide without touching the panel. Used
    /// when hover ownership transfers while presentation must wait (the rail
    /// is animating): the previous owner's exit no longer describes the
    /// current state, so its hide must not fire.
    func cancelPendingHide() {
        generation += 1
    }

    func close() {
        generation += 1
        panel?.orderOut(nil)
        panel = nil
    }

    /// Geometry-only trace of the decision just applied; no-op unless enabled.
    private func trace(
        trigger: String, railFrame: NSRect?, visibleFrame: NSRect,
        naturalSize: NSSize, panel: NSPanel
    ) {
        let trace = HoverGeometryTrace.shared
        guard trace.isEnabled else { return }
        trace.record(
            .init(
                trigger: trigger,
                railFrame: railFrame,
                visibleFrame: visibleFrame,
                naturalSize: naturalSize,
                cardFrame: panel.frame,
                visibleCardCount: HoverGeometryTrace.onScreenWindowCount(width: panel.frame.width)))
    }

    /// Measures on the offscreen host after fixing the width, exactly the way
    /// the render tests measure, so the on-screen panel always receives the
    /// height of the content it is about to show.
    private func naturalSize(of content: SessionInfoView, width: CGFloat) -> NSSize {
        measuringHost.rootView = content
        measuringHost.view.setFrameSize(NSSize(width: width, height: 1))
        measuringHost.view.invalidateIntrinsicContentSize()
        measuringHost.view.needsLayout = true
        measuringHost.view.layoutSubtreeIfNeeded()
        let measured = measuringHost.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude))
        assert(
            measured.height.isFinite && measured.height > 0,
            "unusable natural card height \(measured.height)")
        return NSSize(width: width, height: ceil(max(1, measured.height)))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        document.addSubview(hosting.view)
        scrollView.documentView = document
        panel.contentView = scrollView
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Above the floating rail. Card tracking explicitly retains hover ownership.
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false  // allow wheel/trackpad scrolling without activation
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // No order-in/out animation: an animated predecessor stayed
        // observable while the pointer rested (B13), and hover correctness
        // must never depend on animation timing.
        panel.animationBehavior = .none
        return panel
    }

    private func visibleFrame(for railFrame: NSRect) -> NSRect {
        if let visibleFrameOverride { return visibleFrameOverride() }
        let screens = NSScreen.screens
        let screenIndex = SessionInfoPlacement.preferredScreenIndex(
            panelFrame: railFrame, near: CGPoint(x: railFrame.midX, y: railFrame.midY),
            screenFrames: screens.map { $0.frame })
        return (screenIndex.map { screens[$0] } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: railFrame.minX, y: railFrame.minY - 600, width: max(1, railFrame.width), height: 600)
    }

}

@MainActor
private final class FlippedSessionInfoDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class SessionInfoScrollView: NSScrollView {
    private var hoverTracking: NSTrackingArea?
    var onHoverChanged: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverTracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

/// The hover card's text faces in one place, so the fit tests measure the
/// fonts the card actually draws with.
enum SessionInfoTypography {
    static let title = Font.system(size: 13.5, weight: .semibold)
    static let chatTitle = Font.system(size: 12, weight: .medium)
    static let metadata = Font.system(size: 11)
    static let usageContext = Font.system(size: 8.5, weight: .medium)
    // Usage rows draw with the usage overview's faces (`UsageTypography`)
    // directly: the hover card shows the same limits and must read the same.

    /// Horizontal padding on each side of the card.
    static let horizontalPadding: CGFloat = 13

    static func metadataLabelWidth(cardWidth: CGFloat) -> CGFloat {
        min(108, max(72, cardWidth * 0.32))
    }
}

/// Internal rather than private so the render harness can photograph it.
struct SessionInfoView: View {
    let detail: SessionDetail?
    let title: String
    let usage: SessionUsagePresentation?
    /// The same projected state as the dot under the pointer, so the card's
    /// emphasis cannot drift away from the monitor's red/yellow/green signal.
    let signalState: SessionSignalState
    let signalPresentation: SignalPresentation
    /// Same width as the session monitor rail (caller supplies live panel width).
    let width: CGFloat

    init(
        detail: SessionDetail?, title: String,
        usage: SessionUsagePresentation? = nil,
        signalState: SessionSignalState = .uncertain,
        signalPresentation: SignalPresentation = .dot, width: CGFloat = 300
    ) {
        self.detail = detail
        self.title = title
        self.usage = usage
        self.signalState = signalState
        self.signalPresentation = signalPresentation
        self.width = width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            projectHeader

            if let status {
                statusCallout(status)
            }

            if !metadataLines.isEmpty {
                Divider()
                    .overlay(SignalPalette.color(.hairline).swiftUI)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(metadataLines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.label)
                                .frame(
                                    width: SessionInfoTypography.metadataLabelWidth(cardWidth: width),
                                    alignment: .leading
                                )
                                .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
                                // Wraps rather than shrinks: the labels come
                                // from the detail lines, not a fixed set.
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(line.value)
                                .foregroundStyle(SignalPalette.color(.textPrimary).swiftUI)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(SessionInfoTypography.metadata)
            }

            if let usage {
                usageSection(usage)
            }
        }
        .padding(.horizontal, SessionInfoTypography.horizontalPadding)
        .padding(.vertical, 11)
        .frame(width: width, alignment: .leading)
        .background(SignalPalette.color(.surfaceGlass).withOpacity(0.98).swiftUI)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SignalPalette.color(.hairline).swiftUI, lineWidth: 1)
        }
        .preferredColorScheme(.dark)
    }

    private var status: (label: String, value: String)? {
        detail?.lines.first { $0.label == "Status" }
    }

    private var statusDuration: String? {
        detail?.lines.first { $0.label == "Status seit" }?.value
    }

    private var project: String? {
        detail?.lines.first { $0.label == "Projekt" }?.value
    }

    /// Allowlisted session display title from `SessionDetail` (label `"Chat"`).
    /// Absent when the projector omitted it: never invent a placeholder.
    private var chatTitle: String? {
        detail?.lines.first { $0.label == "Chat" }?.value
    }

    private var projectName: String? {
        project ?? (title.isEmpty ? nil : title)
    }

    private var statusColor: Color {
        SignalPalette.color(SignalPalette.role(for: signalState)).swiftUI
    }

    /// The project name is the card's title; no label repeats what the
    /// position already says. The chat title sits under it in one uniform
    /// line: the projector caps it at `PanelViewModel.chatTitleCharacterCap`,
    /// the view cuts anything still too wide in the middle.
    @ViewBuilder private var projectHeader: some View {
        if let projectName {
            VStack(alignment: .leading, spacing: 3) {
                Text(projectName)
                    .font(SessionInfoTypography.title)
                    .foregroundStyle(SignalPalette.color(.textPrimary).swiftUI)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if let chatTitle, !chatTitle.isEmpty {
                    // Two lines hold the projector's capped title at rail
                    // width; tail truncation is only a backstop.
                    Text(chatTitle)
                        .font(SessionInfoTypography.chatTitle)
                        .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                {
                    if let chatTitle, !chatTitle.isEmpty {
                        return "\(projectName), \(chatTitle)"
                    }
                    return projectName
                }())
        }
    }

    /// The signal is deliberately the loudest element in the card: status is
    /// the reason the card opened, while project and diagnostics provide its
    /// context. No generic hover highlight competes with this state colour.
    private func statusCallout(_ status: (label: String, value: String)) -> some View {
        HStack(spacing: 10) {
            SignalButton(
                style: BeaconStyleFactory.style(for: signalState, reduceMotion: true),
                diameter: 10,
                label: "",
                symbol: SignalSymbolFactory.spec(for: signalState, reduceMotion: true)
            )
            .frame(width: 20, height: 24)
            .environment(\.signalPresentation, signalPresentation)

            VStack(alignment: .leading, spacing: 2) {
                Text("STATUS")
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        statusText(status.value)
                            .fixedSize(horizontal: true, vertical: false)
                        if let statusDuration {
                            durationText(statusDuration)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        statusText(status.value)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let statusDuration {
                            durationText(statusDuration)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(statusColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(statusColor.opacity(0.38), lineWidth: 1)
        }
    }

    private func statusText(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 14.5, weight: .bold))
            .foregroundStyle(statusColor)
    }

    private func durationText(_ value: String) -> some View {
        Text("seit \(value)")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
    }

    /// Everything except the headline blocks (status + project + chat title).
    private var metadataLines: [(label: String, value: String)] {
        detail?.lines.filter {
            $0.label != "Status" && $0.label != "Status seit" && $0.label != "Projekt"
                && $0.label != "Chat" && $0.label != "Aufmerksamkeit"
        } ?? []
    }

    private func usageSection(_ usage: SessionUsagePresentation) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
                .overlay(SignalPalette.color(.hairline).swiftUI)
            // The context gets its own line: truncating it would drop the
            // session-versus-account distinction the numbers depend on.
            VStack(alignment: .leading, spacing: 2) {
                Text("NUTZUNG")
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.7)
                if !usage.contextText.isEmpty {
                    Text(usage.contextText)
                        .font(SessionInfoTypography.usageContext)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(usage.metrics) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        // Label and value side by side when both fit,
                        // otherwise stacked. Neither is ever cut or split.
                        ViewThatFits(in: .horizontal) {
                            // Leading group with one explicit 8 pt gap; no
                            // spacer adds to it.
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                metricLabel(metric.label)
                                metricValue(metric.value, isStale: metric.isStale)
                            }
                            // A value wider than the card wraps here
                            // instead of clipping.
                            VStack(alignment: .leading, spacing: 2) {
                                metricLabel(metric.label)
                                metricValue(metric.value, isStale: metric.isStale, wraps: true)
                            }
                        }
                        if let remaining = metric.remainingFraction {
                            // Dimmed like the usage overview, so an old
                            // value never reads as live.
                            UsageQuotaBar(remainingFraction: remaining)
                                .opacity(metric.isStale ? UsageOverviewLimitView.staleOpacity : 1)
                        }
                        if let detail = metric.detail {
                            Text(detail)
                                .font(UsageTypography.detail)
                                .foregroundStyle(
                                    SignalPalette.color(.textSecondary).swiftUI.opacity(0.78)
                                )
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let note = usage.note {
                usageFootnote(note, font: UsageTypography.note)
            }
            if let age = usage.ageText {
                usageFootnote(age, font: UsageTypography.age)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Nutzung, \(usage.accessibilityLabel)")
    }

    private func metricLabel(_ label: String) -> some View {
        Text(label)
            .font(UsageTypography.label)
            .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI)
            .fixedSize()
    }

    private func metricValue(_ value: String, isStale: Bool, wraps: Bool = false) -> some View {
        Text(value)
            .font(UsageTypography.value)
            .foregroundStyle(
                SignalPalette.color(isStale ? .textSecondary : .textPrimary).swiftUI
            )
            .lineLimit(wraps ? 3 : 1)
            .fixedSize(horizontal: !wraps, vertical: true)
    }

    /// The overview's refresh hint and "Stand" line, in the detail style.
    private func usageFootnote(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(SignalPalette.color(.textSecondary).swiftUI.opacity(0.78))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Quota is intentionally neutral chrome, not a session-state colour. Green,
/// red and violet remain reserved for the signal above the usage section.
struct UsageQuotaBar: View {
    let remainingFraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.white.opacity(0.09))
                Capsule(style: .continuous)
                    .fill(PanelPalette.text.opacity(0.72))
                    .frame(width: geometry.size.width * remainingFraction)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}
