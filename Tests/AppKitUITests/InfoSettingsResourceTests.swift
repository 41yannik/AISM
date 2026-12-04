import XCTest
import AppKit
import SwiftUI
import UIModel
@testable import AppKitUI

/// The Info & Datenschutz tab is the only screen that reads packaged
/// resources, and both ways it could do so were broken:
///
/// - `Bundle.module` traps. SwiftPM generates it with a `fatalError` for the
///   "bundle not found" case, so an .app built without the resource bundle
///   beside its binary did not lose a label, it died: opening the tab crashed
///   the process with EXC_BREAKPOINT inside `Bundle.module`'s initializer
///   (crash report 2026-08-10 14:56).
/// - The privacy markdown was looked up under `subdirectory: "Legal"`, but
///   `.process("Resources")` flattens subdirectories, so the lookup never
///   matched and the privacy section expanded onto nothing in every build.
///
/// Nothing covered either, because the render harness only photographs the tab
/// and a collapsed disclosure group looks identical whether or not it has
/// content.
final class InfoSettingsResourceTests: XCTestCase {

    func testResourceBundleIsFound() {
        XCTAssertNotNil(
            L10n.resourceBundle,
            "without the resource bundle every localized string falls back")
    }

    /// The lookup that shipped empty for the whole life of the feature.
    func testPrivacyDetailsActuallyLoad() throws {
        let details = try XCTUnwrap(
            PrivacySettingsPage.privacyDetails,
            "the privacy disclosure would expand onto nothing")
        let text = String(details.characters)
        XCTAssertFalse(
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(text.contains("# "), "the H1 is stripped, the page has its own heading")
    }

    /// The markdown is the product's privacy promise, so the claims a user
    /// looks for have to be in what is actually displayed, not only in the file.
    func testPrivacyDetailsStateTheLocalOnlyPromise() throws {
        let text = String(try XCTUnwrap(PrivacySettingsPage.privacyDetails).characters)
            .lowercased()
        XCTAssertTrue(text.contains("lokal"), "the local-only claim is the point of the text")
    }

    /// A missing key must degrade to the German text, never to the raw key.
    /// The settings view carried a note that exactly this once shipped, with
    /// "settings.info.title" displayed as a heading.
    func testAnUnknownKeyReturnsItsGermanFallbackNotTheKey() {
        let value = L10n.text("settings.info.doesNotExist", default: "Ersatztext")
        XCTAssertEqual(value, "Ersatztext")
    }

    func testAKnownKeyResolvesFromTheBundle() {
        let value = L10n.text("settings.info.support", default: "FALLBACK")
        XCTAssertEqual(value, "Support öffnen")
        XCTAssertNotEqual(value, "FALLBACK", "the bundled translation must win")
    }

    /// Every key the Info tab asks for exists, so a real build never has to use
    /// a fallback. Catching a typo here is the difference between noticing at
    /// test time and noticing in a screenshot.
    func testEveryInfoTabKeyExistsInTheBundle() throws {
        let bundle = try XCTUnwrap(L10n.resourceBundle)
        let keys = [
            "settings.info.summary", "settings.info.support", "settings.info.providerPending",
            "settings.data.title", "settings.data.description", "settings.data.delete",
            "settings.data.deleted", "settings.data.failed",
            "settings.data.confirm.title", "settings.data.confirm.message",
            "settings.data.confirm.cancel", "settings.data.confirm.delete",
            "startup.already.title", "startup.already.detail",
            "startup.failed.title", "startup.failed.detail", "startup.dismiss",
        ]
        let sentinel = "__missing__"
        for key in keys {
            XCTAssertNotEqual(
                bundle.localizedString(forKey: key, value: sentinel, table: nil),
                sentinel,
                "\(key) is missing from Localizable.strings")
        }
    }

    /// Rendering the tab into a real window is what actually executed the
    /// trapping accessor. Laying it out here would have caught the crash.
    @MainActor
    func testRenderingTheInfoTabDoesNotTrap() {
        let view = PrivacySettingsPage(
            model: makeIsolatedSettingsModel(),
            stateURL: FileManager.default.temporaryDirectory.appendingPathComponent("state.json"),
            actions: SettingsActions()
        )
        .frame(width: SettingsWindowLayout.width, height: 620)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: SettingsWindowLayout.width, height: 620)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        XCTAssertGreaterThan(host.subviews.count, 0, "the tab produced no content")
    }
}
