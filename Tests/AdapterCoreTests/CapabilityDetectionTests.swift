import XCTest
@testable import AdapterCore

final class CapabilityDetectionTests: XCTestCase {

    func testTerminalCapabilities() {
        let d = HostDescriptor(
            profile: HostCatalog.appleTerminal, bundleID: KnownHosts.terminalBundleID,
            detectedVersion: "2.14")
        let caps = CapabilityDetection.capabilities(for: d)
        XCTAssertTrue(caps.contains([.enumerateWindows, .observeFocus, .raiseWindow]))
        XCTAssertFalse(caps.contains(.distinguishTabs))
    }

    func testCursorKnownVersionCapabilities() {
        let d = HostDescriptor(
            profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID,
            detectedVersion: "0.45.1")
        let caps = CapabilityDetection.capabilities(for: d)
        XCTAssertTrue(caps.contains([.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl]))
        XCTAssertFalse(caps.contains(.raiseWindow))
        XCTAssertFalse(caps.contains(.distinguishTabs))
    }

    func testInstalledCursorThreeNineCapabilities() {
        let descriptor = HostDescriptor(
            profile: HostCatalog.cursor,
            bundleID: KnownHosts.cursorBundleID,
            detectedVersion: "3.9.16")
        let capabilities = CapabilityDetection.capabilities(for: descriptor)
        XCTAssertTrue(capabilities.contains(.enumerateWindows))
        XCTAssertTrue(capabilities.contains(.observeFocus))
        XCTAssertFalse(capabilities.contains(.raiseWindow))
        XCTAssertTrue(capabilities.contains(.readWorkspace))
    }

    func testUnknownVersionFallsBackToConservativeDefault() {
        // An unrecognized Cursor build must degrade, never fail entirely.
        let d = HostDescriptor(
            profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID,
            detectedVersion: nil)
        let caps = CapabilityDetection.capabilities(for: d)
        XCTAssertEqual(caps, [.enumerateWindows])
        XCTAssertFalse(caps.contains(.observeFocus))
        XCTAssertFalse(caps.contains(.readWorkspace))
        XCTAssertFalse(caps.isEmpty)
    }

    func testUnverifiedCursorVersionAndWrongBundleUseConservativeDefault() {
        let future = HostDescriptor(
            profile: HostCatalog.cursor,
            bundleID: KnownHosts.cursorBundleID,
            detectedVersion: "99.0"
        )
        let wrongBundle = HostDescriptor(
            profile: HostCatalog.cursor,
            bundleID: "example.foreign.Cursor",
            detectedVersion: "0.45.1"
        )
        for descriptor in [future, wrongBundle] {
            let caps = CapabilityDetection.capabilities(for: descriptor)
            XCTAssertEqual(caps, [.enumerateWindows])
            XCTAssertFalse(caps.contains(.readWorkspace))
        }
    }

    func testInstalledTerminalVersionIsInKnownRange() {
        let descriptor = HostDescriptor(
            profile: HostCatalog.appleTerminal,
            bundleID: KnownHosts.terminalBundleID,
            detectedVersion: "2.15"
        )
        XCTAssertTrue(CapabilityDetection.capabilities(for: descriptor).contains(.observeFocus))
    }

    func testDegradedFeaturesListsMissingCapabilities() {
        let d = HostDescriptor(
            profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID,
            detectedVersion: "0.45.1")
        let degraded = CapabilityDetection.degradedFeatures(for: d)
        XCTAssertEqual(degraded, ["Tab-Unterscheidung", "Direktes AX-Anheben"])
    }

    func testKnownHostsBundleIDs() {
        XCTAssertEqual(KnownHosts.cursorBundleID, "com.todesktop.230313mzl4w4u92")
        XCTAssertEqual(KnownHosts.terminalBundleID, "com.apple.Terminal")
        XCTAssertEqual(KnownHosts.vsCodeBundleID, "com.microsoft.VSCode")
        XCTAssertEqual(
            Set(KnownHosts.allBundleIDs).count, KnownHosts.allBundleIDs.count,
            "one bundle identifier may only belong to one profile")
        XCTAssertTrue(KnownHosts.allBundleIDs.contains("com.google.antigravity-ide"))
    }

    // MARK: Catalog

    /// The user's actual editor. Before the catalog it produced no adapter, no
    /// candidate and no jump, without saying why.
    func testAntigravityIsRecognisedAsAVSCodeFamilyHost() {
        let profile = HostCatalog.profile(bundleID: "com.google.antigravity-ide")

        XCTAssertEqual(profile?.id, "antigravity")
        XCTAssertEqual(profile?.family, .vsCodeFamily)
        let descriptor = HostDescriptor(
            profile: HostCatalog.antigravity, bundleID: "com.google.antigravity-ide",
            detectedVersion: "2.1.1")
        XCTAssertEqual(
            CapabilityDetection.capabilities(for: descriptor),
            [.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl])
    }

    func testUnknownVSCodeForkFallsBackToFamilyDefaults() {
        let profile = HostCatalog.profile(
            bundleID: "com.example.SomeFork", detectedFamily: .vsCodeFamily)

        XCTAssertEqual(profile?.family, .vsCodeFamily)
        let descriptor = HostDescriptor(
            profile: profile!, bundleID: "com.example.SomeFork", detectedVersion: "9.9.9")
        // Discovered, therefore usable, but never treated as a verified host.
        XCTAssertEqual(
            CapabilityDetection.capabilities(for: descriptor),
            CapabilityDetection.conservative)
    }

    func testAnUnknownBundleWithoutAFamilyStaysUnknown() {
        XCTAssertNil(
            HostCatalog.profile(
                bundleID: "com.example.Whatever",
                detectedFamily: nil))
    }

    /// The regression this phase exists for: the conservative set lacks
    /// `observeFocus`, and the resolution service used to require it, so an
    /// untabled version silently produced zero candidates.
    func testUnknownVersionStillMeetsTheResolutionRequirement() {
        let descriptor = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.999.0")
        let capabilities = CapabilityDetection.capabilities(for: descriptor)

        XCTAssertEqual(capabilities, CapabilityDetection.conservative)
        XCTAssertTrue(
            capabilities.contains(CapabilityDetection.requiredForResolution),
            "a degraded host must still take part in correlation")
    }

    func testCursorProfileSurvivesEvenWhenNotInstalled() {
        XCTAssertEqual(HostCatalog.profile(bundleID: KnownHosts.cursorBundleID)?.id, "cursor")
    }

    /// The installed 1.130 family is the only VS Code candidate admitted to
    /// the real matrix. Passing the matrix is still required before release.
    func testVSCodeFamilyDoesNotClaimRawAXRaise() {
        let vsCode = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.130.0")
        XCTAssertEqual(
            CapabilityDetection.capabilities(for: vsCode),
            [.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl])
        XCTAssertTrue(
            CapabilityDetection.degradedFeatures(for: vsCode)
                .contains("Tab-Unterscheidung"))
        XCTAssertTrue(
            CapabilityDetection.degradedFeatures(for: vsCode)
                .contains("Direktes AX-Anheben"))
    }

    func testUnknownVSCodeVersionDegradesInsteadOfClaimingNavigation() {
        for version in ["0.9.0", "1.42.0", "2.130.0", nil] {
            let descriptor = HostDescriptor(
                profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
                detectedVersion: version)
            XCTAssertFalse(
                CapabilityDetection.capabilities(for: descriptor).contains(.observeFocus),
                "version \(version ?? "nil") must not claim focus observation")
            XCTAssertFalse(descriptor.isRealMatrixVerified)
        }
    }

    func testSafeVersionUpdatesKeepCoreCapabilitiesWhileSeparatingRealMatrixVerification() {
        let vsCodeUpdated = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.140.0")
        XCTAssertTrue(
            CapabilityDetection.capabilities(for: vsCodeUpdated)
                .contains([.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl]))
        XCTAssertFalse(CapabilityDetection.isRealMatrixVerified(for: vsCodeUpdated))

        let vsCodeVerified = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.130.0")
        XCTAssertTrue(CapabilityDetection.isRealMatrixVerified(for: vsCodeVerified))

        let antigravityOneThree = HostDescriptor(
            profile: HostCatalog.antigravity, bundleID: "com.google.antigravity-ide",
            detectedVersion: "1.3.5")
        XCTAssertTrue(
            CapabilityDetection.capabilities(for: antigravityOneThree)
                .contains([.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl]))
        XCTAssertFalse(antigravityOneThree.isRealMatrixVerified)

        let windsurf = HostDescriptor(
            profile: HostCatalog.windsurf, bundleID: "com.exafunction.windsurf",
            detectedVersion: "1.9.0")
        let zed = HostDescriptor(
            profile: HostCatalog.zed, bundleID: "dev.zed.Zed",
            detectedVersion: "0.180.0")
        for editor in [windsurf, zed] {
            XCTAssertTrue(
                CapabilityDetection.capabilities(for: editor)
                    .contains([.enumerateWindows, .observeFocus, .readWorkspace, .remoteControl]))
            XCTAssertFalse(editor.isRealMatrixVerified)
        }

        let iterm = HostDescriptor(
            profile: HostCatalog.iterm2, bundleID: "com.googlecode.iterm2",
            detectedVersion: "3.5.10")
        let ghostty = HostDescriptor(
            profile: HostCatalog.ghostty, bundleID: "com.mitchellh.ghostty",
            detectedVersion: "1.1.2")
        let warp = HostDescriptor(
            profile: HostCatalog.warp, bundleID: "dev.warp.Warp-Stable",
            detectedVersion: "v0.2025.03.12")
        for terminal in [iterm, ghostty, warp] {
            XCTAssertTrue(
                CapabilityDetection.capabilities(for: terminal)
                    .contains([.enumerateWindows, .observeFocus, .raiseWindow]))
            XCTAssertFalse(terminal.isRealMatrixVerified)
        }
    }

    func testAForeignBundleIDNeverGetsVSCodeCapabilities() {
        let impostor = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: "com.example.NotCode",
            detectedVersion: "1.130.0")
        XCTAssertFalse(CapabilityDetection.capabilities(for: impostor).contains(.readWorkspace))
    }
}
