import XCTest
import UIModel
@testable import AppKitUI

final class AppSigningStatusTests: XCTestCase {
    func testClassifiesAdHocSignatureWithoutTeamIdentifier() {
        XCTAssertEqual(
            AppSigningStatus.classify(flags: 0x0002, teamIdentifier: nil, certificateCount: 0),
            .adHoc)
    }

    func testTeamIdentifierTakesPriorityOverFlags() {
        XCTAssertEqual(
            AppSigningStatus.classify(
                flags: 0x0002, teamIdentifier: "TEAM123",
                certificateCount: 0),
            .stable(teamIdentifier: "TEAM123"))
    }

    func testMissingSignalsRemainUnknown() {
        XCTAssertEqual(
            AppSigningStatus.classify(flags: 0, teamIdentifier: "  ", certificateCount: 0),
            .unknown)
    }

    /// The local development identity: a certificate, but no team behind it.
    /// Without this case it classified as `.unknown`, which reads like a
    /// broken signature while it is in fact the stable one.
    func testSelfSignedCertificateChainIsLocallySigned() {
        XCTAssertEqual(
            AppSigningStatus.classify(flags: 0, teamIdentifier: nil, certificateCount: 1),
            .locallySigned)
    }

    /// Ad-hoc is the unstable case and stays that way whatever else is
    /// reported, because its designated requirement is the build's own hash.
    func testAdHocFlagWinsOverACertificateCount() {
        XCTAssertEqual(
            AppSigningStatus.classify(flags: 0x0002, teamIdentifier: nil, certificateCount: 3),
            .adHoc)
    }

    /// Onboarding shows its repair card on `== .adHoc`. A locally signed build
    /// must not trigger it: its grant does survive a rebuild.
    func testLocallySignedIsNotAdHoc() {
        let local = AppSigningStatus.classify(flags: 0, teamIdentifier: nil, certificateCount: 1)
        XCTAssertNotEqual(local, .adHoc)
    }

    func testDisplayValueMapsEveryCase() {
        XCTAssertEqual(AppSigningStatus.adHoc.displayValue, .adHoc)
        XCTAssertEqual(AppSigningStatus.locallySigned.displayValue, .locallySigned)
        XCTAssertEqual(AppSigningStatus.stable(teamIdentifier: "T1").displayValue, .team("T1"))
        XCTAssertEqual(AppSigningStatus.unknown.displayValue, .unknown)
    }
}
