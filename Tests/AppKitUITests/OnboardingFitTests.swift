import AppKit
import SwiftUI
import XCTest
import UIModel
@testable import AppCore
@testable import AppKitUI

/// Every setup page has to fit the smallest window without clipping or
/// scrolling. The pages are grouped forms; a form that does not fit scrolls
/// inside an NSScrollView whose document is taller than its viewport, which is
/// exactly what this checks. Set AISM_RENDER_DIR to also write the PNGs.
@MainActor
final class OnboardingFitTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private let sizes: [(name: String, size: NSSize)] = [
        ("780x640", OnboardingWindowLayout.preferredContentSize),
        ("720x574", OnboardingWindowLayout.minimumContentSize),
    ]

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for sub in view.subviews { found += scrollViews(in: sub) }
        return found
    }

    private func assertFits(
        _ fixture: OnboardingFixture, _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for (sizeName, size) in sizes {
            let (host, window) = hostOnboarding(fixture.view, size: size)
            windows.append(window)
            XCTAssertTrue(
                window.styleMask.contains(.fullSizeContentView),
                "measure in the product's window, title bar included",
                file: file, line: line)
            for scroll in scrollViews(in: host) {
                guard let document = scroll.documentView else { continue }
                XCTAssertLessThanOrEqual(
                    document.frame.height, scroll.contentView.bounds.height + 1,
                    "\(label) at \(sizeName) scrolls: document \(document.frame.height) pt "
                        + "in a \(scroll.contentView.bounds.height) pt viewport",
                    file: file, line: line)
            }
            write(host, name: "onboarding-\(label)-\(sizeName)")
        }
    }

    private func write(_ host: NSView, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["AISM_RENDER_DIR"],
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
        else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testWelcomePageFits() {
        assertFits(OnboardingFixture(step: .welcome), "welcome")
    }

    func testToolsPageFitsWithAllToolsKnown() {
        assertFits(OnboardingFixture(step: .tools), "tools")
    }

    /// Every status word that needs an explanation at once: the longest legend.
    func testToolsPageFitsWithEveryStatusExplained() {
        assertFits(
            OnboardingFixture(
                step: .tools,
                detectedStates: [
                    "claude-code": .configured, "codex": .missing,
                    "gemini-cli": .degraded, "grok": .blocked,
                ]), "tools-all-states")
    }

    /// The longest tools page: every status word explained plus the declined
    /// note. This case sets the minimum window height.
    func testToolsPageFitsWithEveryStatusExplainedAndConsentDeclined() {
        let fixture = OnboardingFixture(
            step: .tools,
            detectedStates: [
                "claude-code": .configured, "codex": .missing,
                "gemini-cli": .degraded, "grok": .blocked,
            ])
        fixture.setup.setIntegrationConsent(false)
        assertFits(fixture, "tools-all-states-declined")
    }

    func testMinimumSizeIsPinned() {
        XCTAssertEqual(OnboardingWindowLayout.minimumContentSize, NSSize(width: 720, height: 574))
    }

    func testToolsPageFitsWithConsentDeclinedAndAWarning() async {
        let fixture = OnboardingFixture(step: .tools)
        fixture.setup.setIntegrationConsent(false)
        assertFits(fixture, "tools-declined")
    }

    func testFeaturesPageFitsWhenEverythingIsMissing() {
        assertFits(OnboardingFixture(step: .features), "features-missing")
    }

    func testFeaturesPageFitsWhenEverythingIsGranted() {
        assertFits(
            OnboardingFixture(
                step: .features, axGranted: true, screenGranted: true,
                login: .enabled), "features-granted")
    }

    func testFeaturesPageFitsWithTheLongestRowsAndAFailedSelfTest() async {
        let fixture = OnboardingFixture(
            step: .features, login: .requiresApproval, selfTestPasses: false,
            signing: .adHoc)
        await fixture.setup.runSelfTest()
        guard case .failed = fixture.setup.selfTest else { return XCTFail("expected a failure") }
        assertFits(fixture, "features-failed-test")
    }

    func testFeaturesPageFitsWhenTheIntegrationWasDeclined() async {
        let fixture = OnboardingFixture(step: .features)
        fixture.setup.setIntegrationConsent(false)
        await fixture.setup.runSelfTest()
        XCTAssertEqual(fixture.setup.selfTest, .integrationDeclined)
        assertFits(fixture, "features-declined")
    }
}
