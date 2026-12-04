import XCTest
import AppKit
import SwiftUI
import AppCore
import UIModel
@testable import AppKitUI

/// The navigation-feedback and "back to origin" toasts, measured against the
/// real view (`NavigationFeedbackToastView`/`ReturnToastView`), not a
/// hand-rolled font-width formula. `EmptyStateFitTests` already showed what a
/// hand computation costs: it modelled the beacon at one diameter where
/// `SignalButton` draws it at two, and reported 10 pt of slack where there was
/// 0.6 — one font revision from ellipsizing. This measures the actual laid-out
/// view via `NSHostingView.fittingSize` instead.
///
/// The message set is exhaustive by construction, not sampled: every case of
/// `NavigationController.message(for: RefuseReason)` and
/// `message(for: NavigationFailure)`, plus the inline literals in
/// `NavigationController.swift` and `AppDelegate.swift`. There is no enum to
/// iterate (`NavigationFeedback.message` is a free-form `String`), so this
/// list is kept in sync by hand — grep both files for
/// `NavigationFeedback(message:` and `message(for:` before trusting a change
/// to either against this test.
final class ToastFitTests: XCTestCase {

    private func fittingWidth<V: View>(_ view: V, cappedAt maxWidth: CGFloat) -> CGSize {
        let hosting = NSHostingView(rootView: view.frame(maxWidth: maxWidth))
        hosting.frame = NSRect(x: 0, y: 0, width: maxWidth, height: 400)
        let window = NSWindow(
            contentRect: hosting.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    // MARK: Every real feedback message this app can show

    private static let feedbacks: [NavigationFeedback] = [
        // NavigationController.message(for: RefuseReason) x feedback(for:)
        NavigationFeedback(
            message: "Mehrere Fenster passen – Projektzuordnung nicht eindeutig",
            cause: .ambiguous, primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        // Same refusal for a session that cannot be acknowledged.
        NavigationFeedback(
            message: "Mehrere Fenster passen – Projektzuordnung nicht eindeutig",
            cause: .ambiguous, primary: .selectWindowManually(storageKey: "k"),
            secondary: .retry(storageKey: "k")),
        // NavigationController.navigateToPick: the picked window is gone.
        NavigationFeedback(
            message: "Gewähltes Fenster nicht mehr vorhanden",
            cause: .unbound, primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Kein passendes Fenster gefunden",
            cause: .unbound, primary: .openInNewWindow(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Fensterzuordnung veraltet",
            cause: .staleBinding, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Bedienungshilfen nicht erteilt",
            cause: .accessibilityDenied, primary: .requestAccessibility(storageKey: "k"),
            secondary: .openAccessibilitySettings(storageKey: "k")),
        NavigationFeedback(
            message: "Fensterabfrage zu langsam",
            cause: .lookupTooSlow, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Für diese App gibt es keinen Sprungweg",
            cause: .adapterMissing, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        // NavigationController.message(for: NavigationFailure) x feedback(for:)
        NavigationFeedback(
            message: "Die Ziel-App läuft nicht mehr",
            cause: .appGone, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Aktivierung abgelehnt",
            cause: .raiseFailed, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Die falsche App kam nach vorn",
            cause: .wrongAppInFront, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Falsches Fenster im Vordergrund",
            cause: .wrongWindowInFront, primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Fenster reagiert nicht",
            cause: .verificationTimedOut, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Sprung nicht bestätigt – App ist im Vordergrund",
            cause: .unverifiable, primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Sprung nicht bestätigt – Vordergrund nicht lesbar",
            cause: .unverifiable, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Fenstermenü nicht vollständig lesbar",
            cause: .unverifiable, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Kein Fenster mit diesem Projekt offen",
            cause: .unbound, primary: .openInNewWindow(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Kein Fenster mit diesem Projekt offen",
            cause: .unbound, primary: .selectWindowManually(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Sprung abgebrochen",
            cause: .raiseFailed, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        // Inline literals: NavigationController.swift
        NavigationFeedback(
            message: "Fenstertitel für Projektzuordnung nicht freigegeben",
            cause: .screenRecordingDenied,
            primary: .openScreenRecordingSettings(storageKey: "k"),
            secondary: .retry(storageKey: "k")),
        NavigationFeedback(message: "Bereits in diesem Fenster", cause: .noFailure, primary: nil),
        NavigationFeedback(
            message: "App geöffnet – Tabwahl benötigt Automation",
            cause: .automationDenied, primary: .selectWindowManually(storageKey: "k"),
            secondary: .openAutomationSettings(storageKey: "k")),
        NavigationFeedback(message: "Bereits in dieser App", cause: .noFailure, primary: nil),
        NavigationFeedback(message: "App geöffnet", cause: .noFailure, primary: nil),
        // Inline literals: AppDelegate.swift perform(remedy: .openInNewWindow)
        NavigationFeedback(
            message: "Editor nicht eindeutig – App bitte manuell öffnen",
            cause: .ambiguous, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Neues Fenster wird geöffnet",
            cause: .unbound, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
        NavigationFeedback(
            message: "Neues Fenster konnte nicht geöffnet werden",
            cause: .channelUnavailable, primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k")),
    ]

    /// Every real feedback combination fits the reserved width without its
    /// two-line message needing more height than `toastHeight` reserves.
    func testEveryRealFeedbackFitsTheReservedSize() {
        let maxHeight = HorizontalPanelLayout.toastHeight
        for feedback in Self.feedbacks {
            let size = fittingWidth(
                NavigationFeedbackToastView(feedback: feedback, actions: .inert),
                cappedAt: HorizontalPanelLayout.toastMinimumWidth)
            XCTAssertLessThanOrEqual(
                size.height, maxHeight,
                "\"\(feedback.message)\" needs \(Int(size.height)) pt, reserved \(Int(maxHeight))")
        }
    }

    /// Fitting the reserved height is not the same as fitting without
    /// ellipsis: `.lineLimit(2)` always reports a two-line-tall height,
    /// truncated or not, so the previous test alone could not have caught the
    /// real regression this one exists for — the reserved width was once wide
    /// enough for the capsule but not for its own content, and the message
    /// silently ellipsized at "…Projektzuordnung ni…" while the height check
    /// passed.
    ///
    /// Detected by comparing the SAME message at the SAME available width with
    /// and without the real `lineLimit(2)`: if the unbounded render needs more
    /// height, two lines were not enough and something got cut.
    func testNoRealMessageEllipsizesAtTheReservedWidth() {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        for feedback in Self.feedbacks {
            let textWidth = messageColumnWidth(for: feedback)
            // A degenerate (near-zero or negative) width would make both
            // renders below collapse to the same tiny/zero height and pass by
            // coincidence, hiding the exact failure this test exists to catch.
            XCTAssertGreaterThan(
                textWidth, 60,
                "\"\(feedback.message)\": buttons alone leave only \(Int(textWidth)) pt for text")
            let limited = fittingWidth(
                Text(feedback.message).font(Font(font)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true),
                cappedAt: textWidth)
            let unbounded = fittingWidth(
                Text(feedback.message).font(Font(font))
                    .fixedSize(horizontal: false, vertical: true),
                cappedAt: textWidth)
            XCTAssertEqual(
                limited.height, unbounded.height, accuracy: 0.5,
                "\"\(feedback.message)\" needs \(Int(unbounded.height)) pt unbounded but only "
                    + "\(Int(limited.height)) pt at two lines — it ellipsizes")
        }
    }

    /// Mirrors `NavigationFeedbackToastView.remedyButton`'s exact sizing
    /// (`.fixedSize()`, 11 pt semibold, 9 pt horizontal padding) so the text
    /// column width used above is the width the message actually gets, not a
    /// guess. Real button measurement, not a font-width formula: see
    /// `EmptyStateFitTests`'s doc comment for what a formula got wrong here.
    private func remedyButtonWidth(_ title: String) -> CGFloat {
        let button = Text(title)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 22)
        return fittingWidth(button, cappedAt: 2_000).width
    }

    /// `toastMinimumWidth` minus the toast's own chrome (outer padding, inner
    /// padding, HStack spacing) and the real width of whichever remedy buttons
    /// this feedback shows — mirrors `NavigationFeedbackToastView.body` field
    /// for field.
    private func messageColumnWidth(for feedback: NavigationFeedback) -> CGFloat {
        let outerPadding: CGFloat = 14 * 2
        let innerPadding: CGFloat = 12 * 2
        var width = HorizontalPanelLayout.toastMinimumWidth - outerPadding - innerPadding
        if let primary = feedback.primary {
            width -= remedyButtonWidth(primary.title) + 10
        }
        if let secondary = feedback.secondary {
            width -= remedyButtonWidth(secondary.title) + 10
        }
        return width
    }

    /// The longest single-line names this toast realistically carries: a
    /// full app display name, not a truncated bundle identifier.
    func testReturnToastFitsTheReservedSize() {
        for origin in ["Claude", "Visual Studio Code", "IntelliJ IDEA Ultimate", "Google Chrome"] {
            let size = fittingWidth(
                ReturnToastView(origin: origin, actions: .inert),
                cappedAt: HorizontalPanelLayout.toastMinimumWidth)
            XCTAssertLessThanOrEqual(
                size.height, HorizontalPanelLayout.toastHeight,
                "\"\(origin)\" needs \(Int(size.height)) pt")
            XCTAssertLessThanOrEqual(size.width, HorizontalPanelLayout.toastMinimumWidth)
        }
    }

    func testAccessoryContentOwnsTheReservedToastSize() {
        let feedback = Self.feedbacks[0]
        XCTAssertEqual(
            PanelAccessoryContent.navigation(feedback).preferredSize,
            CGSize(
                width: HorizontalPanelLayout.toastMinimumWidth,
                height: HorizontalPanelLayout.toastHeight))
        XCTAssertEqual(
            PanelAccessoryContent.returnTo("Visual Studio Code").preferredSize.height,
            HorizontalPanelLayout.toastHeight)
    }

    func testAccessoryPriorityIsNavigationThenReturnThenHealth() throws {
        let feedback = Self.feedbacks[0]
        let health = try XCTUnwrap(
            HealthBannerPresentation(
                kind: .hostDegraded, scope: .globalTrackingLoss))

        XCTAssertEqual(
            PanelAccessoryContent.select(
                feedback: feedback, returnOrigin: "Terminal", health: health),
            .navigation(feedback))
        XCTAssertEqual(
            PanelAccessoryContent.select(
                feedback: nil, returnOrigin: "Terminal", health: health),
            .returnTo("Terminal"))
        XCTAssertEqual(
            PanelAccessoryContent.select(
                feedback: nil, returnOrigin: nil, health: health),
            .health(health))
        XCTAssertNil(
            PanelAccessoryContent.select(
                feedback: nil, returnOrigin: nil, health: nil))
    }
}
