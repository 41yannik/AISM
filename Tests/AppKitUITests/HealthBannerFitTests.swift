import XCTest
import AppKit
import SwiftUI
import UIModel
@testable import AppKitUI

/// The floating banner that reports dead tracking while sessions are still
/// listed. It never fitted the rail it floats over: 30 points of capsule plus
/// 10 of clearance in a 52-point window covered the header, and at the rail's
/// 220-point content width its title truncated to "Zustand nicht…". A panel
/// whose job is to say it cannot see anything had become unreadable exactly
/// when it had something to say.
///
/// `EmptyStateFitTests` owns the wording widths for the empty card; this owns
/// them for the banner, which uses the same copy at different sizes.
final class HealthBannerFitTests: XCTestCase {

    private let titleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private let buttonFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    /// HStack spacing 10, the button's 9 pt of horizontal padding on each side,
    /// the capsule's 12, and the banner's own 14 against the window edge.
    // Typed per term: Swift 6.0 (macOS 14 CI) cannot type-check the plain
    // literal sum as CGFloat in reasonable time.
    private let chrome: CGFloat = CGFloat(10) + CGFloat(2 * 9) + CGFloat(2 * 12) + CGFloat(2 * 14)

    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Every reachable banner: one global presentation per dead-tracking
    /// cause, plus the provider-scoped variant of the only cause that has one.
    private var reachablePresentations: [HealthBannerPresentation] {
        EmptyStateKind.all.flatMap { kind -> [HealthBannerPresentation] in
            var scopes: [HealthBannerScope] = [.globalTrackingLoss]
            if kind == .hooksDisabledGlobally { scopes.append(.providerScopedLoss) }
            return scopes.compactMap { HealthBannerPresentation(kind: kind, scope: $0) }
        }
    }

    /// Every cause that can raise the banner, at the width the window promises.
    func testEveryDeadTrackingCauseFitsTheBannerWidth() {
        for presentation in reachablePresentations {
            let action = presentation.kind.actionTitle.map { width($0, buttonFont) } ?? 0
            let needed = width(presentation.title, titleFont) + action + chrome
            XCTAssertLessThanOrEqual(
                needed, HorizontalPanelLayout.healthBannerMinimumWidth,
                "\(presentation.kind)/\(presentation.scope) banner needs \(Int(needed)) pt")
        }
    }

    /// The title is `lineLimit(1)`, so overflow ellipsizes rather than failing
    /// anything. An explicit margin is what makes a font change fail loudly.
    func testTheBannerKeepsHeadroomForFontDrift() {
        for presentation in reachablePresentations {
            let action = presentation.kind.actionTitle.map { width($0, buttonFont) } ?? 0
            let needed = width(presentation.title, titleFont) + action + chrome
            XCTAssertLessThanOrEqual(
                needed, HorizontalPanelLayout.healthBannerMinimumWidth - 8,
                "\(presentation.kind)/\(presentation.scope) has only "
                    + "\(Int(HorizontalPanelLayout.healthBannerMinimumWidth - needed)) pt of slack")
        }
    }

    /// The predicate selects accessory content, while principal geometry stays
    /// tied only to the number of sessions.
    func testHealthBannerSelectionDoesNotChangePrincipalGeometry() {
        let plain = HorizontalPanelLayout.size(sessionCount: 3, maximumWidth: 2_000)
        for kind in EmptyStateKind.all {
            let shows = HorizontalPanelLayout.showsHealthBanner(
                sessionCount: 3, emptyState: kind)
            XCTAssertEqual(
                shows, kind.indicatesDeadTracking || kind == .stateRecovered, "\(kind)")

            let size = HorizontalPanelLayout.size(
                sessionCount: 3, maximumWidth: 2_000, emptyState: kind)
            XCTAssertEqual(size, plain, "\(kind)")
        }
    }

    /// With no sessions the empty card carries the message instead, so the rail
    /// must not reserve banner space on top of it.
    func testAnEmptyRailDoesNotReserveBannerSpace() {
        for kind in EmptyStateKind.all {
            XCTAssertFalse(
                HorizontalPanelLayout.showsHealthBanner(sessionCount: 0, emptyState: kind),
                "\(kind)")
        }
        XCTAssertFalse(
            HorizontalPanelLayout.showsHealthBanner(sessionCount: 3, emptyState: nil))
    }

    func testPresentationSeparatesGlobalAndProviderScopedCopy() {
        let global = HorizontalPanelLayout.healthBanner(
            sessionCount: 2, emptyState: .hooksDisabledGlobally,
            otherProvidersDeliverEvidence: false)
        let scoped = HorizontalPanelLayout.healthBanner(
            sessionCount: 2, emptyState: .hooksDisabledGlobally,
            otherProvidersDeliverEvidence: true)

        XCTAssertEqual(global?.scope, .globalTrackingLoss)
        XCTAssertEqual(scoped?.scope, .providerScopedLoss)
        XCTAssertEqual(global?.title, "Hooks sind deaktiviert")
        XCTAssertEqual(scoped?.title, "Claude Code ist stumm")
        XCTAssertNotEqual(global?.accessibilityLabel, scoped?.accessibilityLabel)
        XCTAssertTrue(global?.accessibilityLabel.contains("Gesamtes") == true)
        XCTAssertTrue(scoped?.accessibilityLabel.contains("Claude Code") == true)
        XCTAssertEqual(global?.usesAlarmEmphasis, true)
        XCTAssertEqual(scoped?.usesAlarmEmphasis, false)
    }

    // MARK: What the banner says

    /// A global outage names the cause. One shared sentence for all four read
    /// the same whether the state file cannot be written or the installed
    /// command points at another build, while the button beside it already
    /// offered four different fixes.
    func testEveryGlobalCauseGetsItsOwnTitle() throws {
        var titles: [EmptyStateKind: String] = [:]
        for kind in EmptyStateKind.all where kind.indicatesDeadTracking {
            let presentation = try XCTUnwrap(
                HealthBannerPresentation(kind: kind, scope: .globalTrackingLoss))
            titles[kind] = presentation.title
        }

        XCTAssertEqual(titles[.hostDegraded], "Speichern schlägt fehl")
        XCTAssertEqual(titles[.hooksDisabledGlobally], "Hooks sind deaktiviert")
        XCTAssertEqual(titles[.integrationPointsElsewhere], "Statusquelle veraltet")
        XCTAssertEqual(titles[.integrationBrokenTarget], "Statusanbindung defekt")
        XCTAssertEqual(
            Set(titles.values).count, titles.count,
            "two causes with the same wording tell the user nothing about which one it is")
    }

    /// The provider-scoped copy stays scoped: there the provider IS the news,
    /// because the other providers keep delivering evidence.
    func testTheProviderScopedTitleStaysProviderScoped() throws {
        let scoped = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hooksDisabledGlobally, scope: .providerScopedLoss))
        XCTAssertEqual(scoped.title, "Claude Code ist stumm")
        XCTAssertFalse(scoped.usesAlarmEmphasis)
    }

    /// A cause that cannot raise the banner has no banner wording either.
    /// `hooksMissing` in particular is a partial-setup signal, never a
    /// dead-tracking one, so it must be unrepresentable rather than carry copy
    /// that would encode a state the product never reaches.
    func testACauseThatCannotRaiseTheBannerCannotBeRepresented() {
        for kind in EmptyStateKind.all
        where !kind.indicatesDeadTracking && kind != .stateRecovered {
            for scope in [HealthBannerScope.globalTrackingLoss, .providerScopedLoss] {
                XCTAssertNil(HealthBannerPresentation(kind: kind, scope: scope), "\(kind)")
            }
        }
        XCTAssertNil(HealthBannerPresentation(kind: .hooksMissing, scope: .globalTrackingLoss))
        XCTAssertNil(HealthBannerPresentation(kind: .stateRecovered, scope: .providerScopedLoss))
        XCTAssertNil(
            HorizontalPanelLayout.healthBanner(
                sessionCount: 3, emptyState: .hooksMissing))
    }

    func testRecoveredStateUsesANeutralGlobalBanner() throws {
        let presentation = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .stateRecovered, scope: .globalTrackingLoss))

        XCTAssertEqual(presentation.title, "Zustand wiederhergestellt")
        XCTAssertEqual(
            presentation.accessibilityLabel,
            "Hinweis: Zustand wiederhergestellt")
        XCTAssertFalse(presentation.usesAlarmEmphasis)
    }

    /// The spoken label keeps the scope prefix and adds the cause, so a global
    /// outage and a provider-scoped one never sound alike.
    func testAccessibilityLabelsCarryScopeAndCause() throws {
        for presentation in reachablePresentations {
            let label = presentation.accessibilityLabel
            XCTAssertTrue(label.contains(presentation.kind.title), label)
            switch presentation.scope {
            case .globalTrackingLoss:
                if presentation.kind == .stateRecovered {
                    XCTAssertTrue(label.hasPrefix("Hinweis:"), label)
                } else {
                    XCTAssertTrue(label.hasPrefix("Gesamtes Tracking gestört:"), label)
                }
            case .providerScopedLoss:
                XCTAssertTrue(label.hasPrefix("Claude Code meldet nichts:"), label)
            }
        }
    }

    func testHealthAccessoryOwnsTheReservedBannerSize() throws {
        let presentation = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hostDegraded, scope: .globalTrackingLoss))
        XCTAssertEqual(
            PanelAccessoryContent.health(presentation).preferredSize,
            CGSize(
                width: HorizontalPanelLayout.healthBannerMinimumWidth,
                height: HorizontalPanelLayout.healthBannerHeight))
    }

    // MARK: Real layout, not a hand-modeled chrome budget

    private func fittingWidth<V: View>(_ view: V, cappedAt maxWidth: CGFloat) -> CGSize {
        let hosting = NSHostingView(rootView: view.frame(maxWidth: maxWidth))
        hosting.frame = NSRect(x: 0, y: 0, width: maxWidth, height: 200)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    /// The chrome constant above is a hand-copied model of the real view's
    /// padding and spacing — exactly the kind of model that drifted once
    /// already (see the beacon miscount in `EmptyStateFitTests`). This renders
    /// the real `HealthBannerView` at the real reserved width and height
    /// instead, so nothing about its own chrome needs to be modeled by hand.
    func testEveryRealBannerFitsTheReservedHeight() {
        for presentation in reachablePresentations {
            let size = fittingWidth(
                HealthBannerView(presentation: presentation, actions: .inert),
                cappedAt: HorizontalPanelLayout.healthBannerMinimumWidth)
            XCTAssertLessThanOrEqual(
                size.height, HorizontalPanelLayout.healthBannerHeight,
                "\(presentation.kind)/\(presentation.scope) banner needs \(Int(size.height)) pt")
        }
    }

    func testViewReceivesAndSpeaksTheCompletePresentation() throws {
        let global = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hooksDisabledGlobally, scope: .globalTrackingLoss))
        let scoped = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hooksDisabledGlobally, scope: .providerScopedLoss))

        XCTAssertEqual(
            HealthBannerView(presentation: global, actions: .inert).accessibilityText,
            global.accessibilityLabel)
        XCTAssertEqual(
            HealthBannerView(presentation: scoped, actions: .inert).accessibilityText,
            scoped.accessibilityLabel)
        XCTAssertNotEqual(global.accessibilityLabel, scoped.accessibilityLabel)
    }

    /// `.frame(height: 30)` in `HealthBannerView` never grows, unlike the
    /// toast's `minHeight`, so an overlong title would not add height — it
    /// would silently ellipsize instead. Caught the same way as
    /// `ToastFitTests.testNoRealMessageEllipsizesAtTheReservedWidth`: at the
    /// width the title actually gets once the real button width (now
    /// `.fixedSize()`, see `HealthBannerView`) is subtracted, a `lineLimit(1)`
    /// Text always reports exactly one line's height whether or not it
    /// truncated — comparing that against the SAME text unbounded (wrapping
    /// instead of clipping) is what tells them apart: if the unbounded render
    /// needs more than one line, the limited one was cutting something off.
    func testNoRealBannerTitleEllipsizesAtTheReservedWidth() {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let chrome: CGFloat = CGFloat(10) + CGFloat(2 * 12) + CGFloat(2 * 14)  // HStack spacing + capsule + edge padding
        for presentation in reachablePresentations {
            let kind = presentation.kind
            var textWidth = HorizontalPanelLayout.healthBannerMinimumWidth - chrome
            if let action = kind.actionTitle {
                textWidth -=
                    fittingWidth(
                        Text(action).font(.system(size: 11, weight: .semibold))
                            .lineLimit(1).fixedSize(),
                        cappedAt: 2_000
                    ).width
                    + 10
            }
            XCTAssertGreaterThan(
                textWidth, 40, "\(kind): the button alone leaves \(Int(textWidth)) pt for the title")
            let limited = fittingWidth(
                Text(presentation.title).font(Font(font)).lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true),
                cappedAt: textWidth)
            let unbounded = fittingWidth(
                Text(presentation.title).font(Font(font))
                    .fixedSize(horizontal: false, vertical: true),
                cappedAt: textWidth)
            XCTAssertEqual(
                limited.height, unbounded.height, accuracy: 0.5,
                "\(kind) title needs \(Int(unbounded.height)) pt unbounded but only "
                    + "\(Int(limited.height)) pt at one line — it ellipsizes")
        }
    }
}
