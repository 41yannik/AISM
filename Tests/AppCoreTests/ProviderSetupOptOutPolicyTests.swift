import XCTest
import UIModel
@testable import AppCore

/// Removing the hooks used to last exactly as long as the process: the flag
/// lived in memory and the next launch reconciled every provider straight back,
/// so from the outside the uninstall simply did not work.
final class ProviderSetupOptOutPolicyTests: XCTestCase {

    func testNoOptOutMeansNormalBehaviour() {
        XCTAssertEqual(
            ProviderSetupOptOutPolicy.onLaunch(optedOut: false, reofferDeclined: false),
            .setUpAutomatically)
    }

    /// A stale "declined" from an earlier round must not leak into a state
    /// where nothing was opted out.
    func testDeclinedWithoutOptOutIsStillNormal() {
        XCTAssertEqual(
            ProviderSetupOptOutPolicy.onLaunch(optedOut: false, reofferDeclined: true),
            .setUpAutomatically)
    }

    func testOptedOutAndUnaskedOffersOnce() {
        XCTAssertEqual(
            ProviderSetupOptOutPolicy.onLaunch(optedOut: true, reofferDeclined: false),
            .askWhetherToResume)
    }

    func testOptedOutAndDeclinedStaysSilentForever() {
        XCTAssertEqual(
            ProviderSetupOptOutPolicy.onLaunch(optedOut: true, reofferDeclined: true),
            .staySilent)
    }

    /// The promise is "no unattended write", and it holds from the moment of
    /// the opt-out, not from the moment the question is answered. Otherwise a
    /// launch could write before anyone saw the dialog.
    func testUnattendedWritesStopWhileAnOptOutStands() {
        XCTAssertFalse(ProviderSetupOptOutPolicy.mayReconcileUnattended(optedOut: true))
        XCTAssertTrue(ProviderSetupOptOutPolicy.mayReconcileUnattended(optedOut: false))
    }

    /// Whether the offer was declined is irrelevant to the write question: as
    /// long as the opt-out stands, nothing unattended writes.
    func testTheAnswerToTheOfferDoesNotUnlockWriting() {
        for declined in [true, false] {
            let action = ProviderSetupOptOutPolicy.onLaunch(
                optedOut: true, reofferDeclined: declined)
            XCTAssertNotEqual(action, .setUpAutomatically)
            XCTAssertFalse(
                ProviderSetupOptOutPolicy.mayReconcileUnattended(optedOut: true))
        }
    }
}

/// The decision has to survive a restart, which is the whole point.
final class ProviderSetupOptOutPersistenceTests: XCTestCase {

    private final class MemoryStore: KeyValueStore, @unchecked Sendable {
        private var strings: [String: String] = [:]
        private var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    func testOptOutIsReadBackFromTheSameBacking() throws {
        let backing = MemoryStore()

        try SettingsStore(backing: backing).recordProviderSetupOptOut()

        // A second store over the same backing stands in for the next launch.
        XCTAssertTrue(SettingsStore(backing: backing).providerSetupOptedOut)
        XCTAssertFalse(SettingsStore(backing: backing).providerSetupReofferDeclined)
    }

    func testDeclineIsRememberedSeparately() throws {
        let backing = MemoryStore()
        let store = SettingsStore(backing: backing)
        try store.recordProviderSetupOptOut()
        store.providerSetupReofferDeclined = true

        let next = SettingsStore(backing: backing)
        XCTAssertEqual(
            ProviderSetupOptOutPolicy.onLaunch(
                optedOut: next.providerSetupOptedOut,
                reofferDeclined: next.providerSetupReofferDeclined),
            .staySilent)
    }

    func testDefaultsAreOffSoAFreshInstallIsUnaffected() {
        let store = SettingsStore(backing: MemoryStore())
        XCTAssertFalse(store.providerSetupOptedOut)
        XCTAssertFalse(store.providerSetupReofferDeclined)
    }

    /// First-run consent: until setup is finished no unattended path writes,
    /// even though nothing was opted out.
    func testPendingOnboardingHoldsUnattendedWritesBack() {
        XCTAssertFalse(
            ProviderSetupOptOutPolicy.mayReconcileUnattended(
                optedOut: false, onboardingPending: true))
        XCTAssertFalse(
            ProviderSetupOptOutPolicy.mayReconcileUnattended(
                optedOut: true, onboardingPending: true))
    }

    /// Existing installations (setup completed) behave exactly as before.
    func testCompletedOnboardingLeavesTheDecisionToTheOptOutAlone() {
        XCTAssertTrue(
            ProviderSetupOptOutPolicy.mayReconcileUnattended(
                optedOut: false, onboardingPending: false))
        XCTAssertTrue(ProviderSetupOptOutPolicy.mayReconcileUnattended(optedOut: false))
        XCTAssertFalse(
            ProviderSetupOptOutPolicy.mayReconcileUnattended(
                optedOut: true, onboardingPending: false))
    }

    // MARK: Headless serve (persisted settings, fail closed)

    private final class Memory: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    func testHeadlessServeWritesNothingWithoutReadableSettings() {
        XCTAssertFalse(ProviderSetupOptOutPolicy.mayReconcileUnattended(settings: nil))
    }

    func testHeadlessServeWaitsForTheFirstRunConsent() {
        let store = SettingsStore(backing: Memory())
        XCTAssertFalse(
            ProviderSetupOptOutPolicy.mayReconcileUnattended(settings: store),
            "fresh preferences: onboarding has not asked yet")
        store.onboardingSetupStep = .features
        XCTAssertTrue(ProviderSetupOptOutPolicy.mayReconcileUnattended(settings: store))
    }

    func testHeadlessServeKeepsWorkingForCompletedInstallationsAndHonoursOptOut() throws {
        let store = SettingsStore(backing: Memory())
        store.onboardingCompleted = true
        XCTAssertTrue(ProviderSetupOptOutPolicy.mayReconcileUnattended(settings: store))
        try store.recordProviderSetupOptOut()
        XCTAssertFalse(ProviderSetupOptOutPolicy.mayReconcileUnattended(settings: store))
    }
}
