import XCTest
@testable import UIModel

final class OnboardingSetupTests: XCTestCase {
    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    private let stepKey = "de.yannik.AISessionMonitor.onboardingStep"

    func testStepsAreNumberedAndLinked() {
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .tools, .features])
        XCTAssertEqual(OnboardingStep.allCases.map(\.number), [1, 2, 3])
        XCTAssertEqual(OnboardingStep.count, 3)
        XCTAssertEqual(OnboardingStep.welcome.next, .tools)
        XCTAssertNil(OnboardingStep.features.next)
        XCTAssertNil(OnboardingStep.welcome.previous)
        XCTAssertEqual(OnboardingStep.features.previous, .tools)
    }

    // MARK: Migration of the stored step (rule 5)

    func testLegacyStepValuesMigrateWithoutSkippingTheConsent() {
        XCTAssertEqual(OnboardingStep.restoring(storedRaw: "statusSource"), .welcome)
        XCTAssertEqual(OnboardingStep.restoring(storedRaw: "accessibility"), .tools)
        XCTAssertEqual(
            OnboardingStep.restoring(storedRaw: "systemCheck"), .tools,
            "a legacy value must never land past the new consent page")
    }

    func testMissingAndUnknownStoredValuesStartAtTheBeginning() {
        XCTAssertEqual(OnboardingStep.restoring(storedRaw: nil), .welcome)
        XCTAssertEqual(OnboardingStep.restoring(storedRaw: "from-a-newer-build"), .welcome)
    }

    func testNewValuesRoundTripThroughTheStoreAndLegacyValuesMigrateOnRead() {
        let backing = MemoryKeyValueStore()
        let store = SettingsStore(backing: backing)
        XCTAssertEqual(store.onboardingSetupStep, .welcome)
        store.onboardingSetupStep = .features
        XCTAssertEqual(backing.strings[stepKey], "features")
        XCTAssertEqual(store.onboardingSetupStep, .features)

        backing.strings[stepKey] = "systemCheck"
        XCTAssertEqual(store.onboardingSetupStep, .tools)
        XCTAssertEqual(backing.strings[stepKey], "systemCheck", "reading never rewrites the store")
    }

    func testMigrationLeavesCompletionAndOtherFlagsAlone() {
        let backing = MemoryKeyValueStore()
        backing.bools["de.yannik.AISessionMonitor.onboardingCompleted"] = true
        backing.strings[stepKey] = "systemCheck"
        let store = SettingsStore(backing: backing)
        _ = store.onboardingSetupStep
        XCTAssertTrue(store.onboardingCompleted)
    }

    // MARK: Gates

    func testOnlyTheLastPageFinishesAndEveryOtherPageAdvances() {
        for step in OnboardingStep.allCases {
            let state = OnboardingState(step: step)
            XCTAssertEqual(state.canFinish, step == .features)
            XCTAssertEqual(state.canAdvance, step != .features)
        }
    }

    func testConsentIsOnByDefault() {
        XCTAssertTrue(OnboardingState().integrationConsent)
    }

    func testConsentIsAppliedOnlyWhenItDiffersFromWhatIsAlreadyInEffect() {
        let yes = OnboardingState(step: .tools, integrationConsent: true)
        let no = OnboardingState(step: .tools, integrationConsent: false)
        XCTAssertEqual(yes.consentToApply(lastApplied: nil), true)
        XCTAssertEqual(no.consentToApply(lastApplied: nil), false)
        XCTAssertNil(yes.consentToApply(lastApplied: true))
        XCTAssertNil(no.consentToApply(lastApplied: false))
        XCTAssertEqual(yes.consentToApply(lastApplied: false), true)
        XCTAssertEqual(no.consentToApply(lastApplied: true), false)
    }

    // MARK: Choices

    func testEveryFeatureNamesWhereItCanBeChangedLater() {
        XCTAssertEqual(OnboardingChoices.features.map(\.kind), OnboardingFeature.Kind.allCases)
        for feature in OnboardingChoices.features {
            XCTAssertTrue(feature.settingsLocation.hasPrefix("Einstellungen › "), feature.id)
            XCTAssertTrue(feature.settingsLocation.contains(feature.pane.title), feature.id)
        }
        let byKind = Dictionary(
            uniqueKeysWithValues:
                OnboardingChoices.features.map { ($0.kind, $0.pane) })
        XCTAssertEqual(byKind[.windowJump], .permissions)
        XCTAssertEqual(byKind[.terminalTab], .permissions)
        XCTAssertEqual(byKind[.windowTitles], .permissions)
        XCTAssertEqual(byKind[.startAtLogin], .general)
        XCTAssertEqual(byKind[.signalPresentation], .general)
    }

    func testConsentPointsAtTheExistingGlobalIntegrationControl() {
        let consent = OnboardingChoices.integrationConsent
        XCTAssertEqual(consent.title, "AISM bindet sich in erkannte Tools ein (nur Statussignale)")
        XCTAssertEqual(
            consent.settingsLocation,
            "Einstellungen › Datenschutz › Einbindung in KI-Tools")
        XCTAssertFalse(consent.declinedNote.isEmpty)
    }

    func testChangeLaterNoteNamesEverySettingsPageTheChoicesLiveOn() {
        let note = OnboardingChoices.changeLaterNote
        for feature in OnboardingChoices.features {
            XCTAssertTrue(note.contains(feature.pane.title), feature.title)
        }
        XCTAssertEqual(
            note,
            "Später änderbar in den Einstellungen unter Berechtigungen "
                + "und Allgemein.")
        XCTAssertEqual(
            note.components(separatedBy: "Einstellungen").count, 2,
            "names the settings once, not one path per page")
        XCTAssertFalse(note.contains("›"), "two paths in one line read as one broken path")
    }

    func testPermissionCopyStatesWhatItNeverDoes() {
        let features = OnboardingChoices.features
        for kind in [OnboardingFeature.Kind.windowJump, .terminalTab, .windowTitles, .startAtLogin] {
            XCTAssertNotNil(features.first { $0.kind == kind }?.never, "\(kind)")
        }
    }
}
