import XCTest
import DomainCore
@testable import UIModel

final class SettingsStoreTests: XCTestCase {

    final class FlagKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        var flags: [String: StoredFlag] = [:]
        var writes: [String: Bool] = [:]
        var rejectsWrites = false

        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) {
            guard !rejectsWrites else { return }
            bools[key] = value
            writes[key] = value
            flags[key] = .recorded(value)
        }
        func storedFlag(forKey key: String) -> StoredFlag { flags[key] ?? .unrecorded }
    }

    private var optOutKey: String {
        "de.yannik.AISessionMonitor.providerSetupOptedOut"
    }

    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    }

    func store() -> (SettingsStore, MemoryKeyValueStore) {
        let backing = MemoryKeyValueStore()
        return (SettingsStore(backing: backing), backing)
    }

    func testDefaultsAreNilSpecAndEnabled() {
        let (s, _) = store()
        XCTAssertNil(s.hotkeySpec)
        XCTAssertFalse(s.hotkeyDisabled)
        XCTAssertFalse(s.onboardingCompleted)
        XCTAssertEqual(s.onboardingSetupStep, .welcome)
    }

    func testSignalPresentationDefaultsToDotsAndRoundTrips() {
        let (store, backing) = store()
        XCTAssertEqual(store.signalPresentation, .dot)
        store.signalPresentation = .symbol
        XCTAssertEqual(store.signalPresentation, .symbol)
        backing.strings["de.yannik.AISessionMonitor.signalPresentation"] = "sparkles"
        XCTAssertEqual(store.signalPresentation, .dot)
    }

    func testHotkeySpecRoundTrips() {
        let (s, _) = store()
        s.hotkeySpec = "cmd+shift+k"
        XCTAssertEqual(s.hotkeySpec, "cmd+shift+k")
        s.hotkeySpec = nil
        XCTAssertNil(s.hotkeySpec)
    }

    func testHotkeyDisabledRoundTrips() {
        let (s, _) = store()
        s.hotkeyDisabled = true
        XCTAssertTrue(s.hotkeyDisabled)
    }

    func testOnboardingCompletedRoundTrips() {
        let (s, _) = store()
        s.onboardingCompleted = true
        XCTAssertTrue(s.onboardingCompleted)
    }

    func testOnboardingProgressRoundTrips() {
        let (s, _) = store()
        s.onboardingSetupStep = .tools
        XCTAssertEqual(s.onboardingSetupStep, .tools)
    }

    func testInvalidStoredOnboardingStepFallsBackSafely() {
        let (s, backing) = store()
        backing.setString("future-step", forKey: "de.yannik.AISessionMonitor.onboardingStep")
        XCTAssertEqual(s.onboardingSetupStep, .welcome)
    }

    /// First-run consent gate: pending until setup has passed the tools page
    /// or was completed. Completed installations are never pending.
    func testIntegrationConsentIsPendingUntilTheToolsPageIsPassed() {
        let (s, _) = store()
        XCTAssertTrue(s.integrationConsentPending)
        s.onboardingSetupStep = .tools
        XCTAssertTrue(s.integrationConsentPending)
        s.onboardingSetupStep = .features
        XCTAssertFalse(s.integrationConsentPending)
    }

    func testCompletedSetupIsNeverPendingWhateverStepIsStored() {
        let (s, backing) = store()
        s.onboardingCompleted = true
        XCTAssertFalse(s.integrationConsentPending)
        backing.setString("accessibility", forKey: "de.yannik.AISessionMonitor.onboardingStep")
        XCTAssertFalse(
            s.integrationConsentPending,
            "an existing installation must keep its unattended maintenance")
    }

    func testEffectiveHotkeyDefaultsToToggle() {
        let (s, _) = store()
        XCTAssertEqual(s.effectiveHotkey(), HotkeyConfig.defaultToggle)
    }

    func testEffectiveHotkeyParsesStoredSpec() {
        let (s, _) = store()
        s.hotkeySpec = "cmd+shift+k"
        XCTAssertEqual(s.effectiveHotkey(), try? HotkeyConfig.parse("cmd+shift+k"))
    }

    func testEffectiveHotkeyNilWhenDisabled() {
        let (s, _) = store()
        s.hotkeySpec = "cmd+shift+k"
        s.hotkeyDisabled = true
        XCTAssertNil(s.effectiveHotkey())
    }

    func testEffectiveHotkeyFallsBackToDefaultOnCorruptSpec() {
        let (s, backing) = store()
        backing.setString("garbage-!!", forKey: "de.yannik.AISessionMonitor.hotkeySpec")
        XCTAssertEqual(s.effectiveHotkey(), HotkeyConfig.defaultToggle)
    }

    /// Chosen behavior for a chord persisted before the reserved-chord
    /// policy: launch never registers it and uses the default instead, and
    /// the stored value is left as it was (no silent rewrite).
    func testEffectiveHotkeyFallsBackToDefaultForAPersistedReservedChord() {
        let (s, backing) = store()
        backing.setString("cmd+c", forKey: "de.yannik.AISessionMonitor.hotkeySpec")
        XCTAssertEqual(s.effectiveHotkey(), HotkeyConfig.defaultToggle)
        XCTAssertEqual(s.hotkeySpec, "cmd+c")
    }

    /// A temporary directory removed after the test. Preference tests write
    /// plist files here instead of naming a CFPreferences suite, which would
    /// leave a file behind in `~/Library/Preferences`.
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testPreferenceFilesKeepAcceptancePreferencesIsolated() throws {
        let directory = try temporaryDirectory()
        let first = SettingsStore(
            backing: PlistFileKeyValueStore(
                url: directory.appendingPathComponent("a.plist")))
        let second = SettingsStore(
            backing: PlistFileKeyValueStore(
                url: directory.appendingPathComponent("b.plist")))
        first.hotkeySpec = "cmd+shift+k"
        first.onboardingCompleted = true

        XCTAssertEqual(first.hotkeySpec, "cmd+shift+k")
        XCTAssertTrue(first.onboardingCompleted)
        XCTAssertNil(second.hotkeySpec)
        XCTAssertFalse(second.onboardingCompleted)
    }

    // MARK: Provider setup opt-out

    func testOptOutEvidenceUnionIsFailClosed() {
        XCTAssertEqual(SettingsStore.unionOfOptOutEvidence([.unrecorded]), .unrecorded)
        XCTAssertEqual(
            SettingsStore.unionOfOptOutEvidence([.recorded(false), .recorded(true)]),
            .recorded(true))
        XCTAssertEqual(
            SettingsStore.unionOfOptOutEvidence([.recorded(true), .unreadable]),
            .unreadable)
        XCTAssertEqual(
            SettingsStore.unionOfOptOutEvidence([.recorded(false), .unrecorded]),
            .recorded(false))
    }

    func testLegacyOptOutBlocksUnattendedWrites() {
        let recording = FlagKeyValueStore()
        let legacy = FlagKeyValueStore()
        legacy.setBool(true, forKey: optOutKey)

        let store = SettingsStore(backing: recording, legacyOptOutDomains: [legacy])

        XCTAssertEqual(
            store.providerSetupOptOutEvidencePerDomain,
            [.unrecorded, .recorded(true)])
        XCTAssertTrue(store.providerSetupOptedOut)
    }

    func testUnreadableLegacyDomainFailsClosed() {
        let store = SettingsStore(
            backing: FlagKeyValueStore(), legacyOptOutDomains: [nil])

        XCTAssertEqual(store.providerSetupOptOutEvidence, .unreadable)
        XCTAssertTrue(store.providerSetupOptedOut)
    }

    func testRecordingOptOutWritesOnlyCanonicalDomain() throws {
        let recording = FlagKeyValueStore()
        let legacy = FlagKeyValueStore()
        let store = SettingsStore(backing: recording, legacyOptOutDomains: [legacy])

        try store.recordProviderSetupOptOut()

        XCTAssertEqual(recording.writes[optOutKey], true)
        XCTAssertTrue(legacy.writes.isEmpty)
    }

    func testRevocationClearsReadableTrueWithoutCreatingLegacyKey() throws {
        let recording = FlagKeyValueStore()
        let legacyTrue = FlagKeyValueStore()
        let legacyAbsent = FlagKeyValueStore()
        recording.setBool(true, forKey: optOutKey)
        legacyTrue.setBool(true, forKey: optOutKey)
        recording.writes.removeAll()
        legacyTrue.writes.removeAll()
        let store = SettingsStore(
            backing: recording, legacyOptOutDomains: [legacyTrue, legacyAbsent])

        let rewritten = try store.revokeProviderSetupOptOut()

        XCTAssertEqual(rewritten, [0], "only the legacy domain that held true was written")
        XCTAssertFalse(store.providerSetupOptedOut)
        XCTAssertEqual(recording.writes[optOutKey], false)
        XCTAssertEqual(legacyTrue.writes[optOutKey], false)
        XCTAssertTrue(legacyAbsent.writes.isEmpty)
    }

    func testRevocationRefusesUnreadableLegacyBeforeAnyWrite() {
        let recording = FlagKeyValueStore()
        let legacy = FlagKeyValueStore()
        recording.setBool(true, forKey: optOutKey)
        legacy.flags[optOutKey] = .unreadable
        recording.writes.removeAll()
        let store = SettingsStore(backing: recording, legacyOptOutDomains: [legacy])

        XCTAssertThrowsError(try store.revokeProviderSetupOptOut()) { error in
            XCTAssertEqual(
                error as? ProviderSetupOptOutPersistenceError,
                .unreadableLegacyDomain(index: 0))
        }
        XCTAssertTrue(recording.writes.isEmpty)
        XCTAssertTrue(legacy.writes.isEmpty)
        XCTAssertTrue(store.providerSetupOptedOut)
    }

    func testRejectedCanonicalWriteDoesNotPretendOptOutPersisted() {
        let recording = FlagKeyValueStore()
        recording.rejectsWrites = true
        let store = SettingsStore(backing: recording)

        XCTAssertThrowsError(try store.recordProviderSetupOptOut()) { error in
            XCTAssertEqual(
                error as? ProviderSetupOptOutPersistenceError,
                .recordingDomainRejectedWrite)
        }
        XCTAssertFalse(store.providerSetupOptedOut)
    }

    /// `UserDefaultsKeyValueStore` and `PlistFileKeyValueStore` both read
    /// flags through this one parser, so it carries the malformed-value rule.
    func testStoredFlagParsingIsFailClosed() {
        XCTAssertEqual(StoredFlag.parse(nil), .unrecorded)
        XCTAssertEqual(StoredFlag.parse(NSNumber(value: true)), .recorded(true))
        XCTAssertEqual(StoredFlag.parse(NSNumber(value: 0)), .recorded(false))
        for spelling in ["1", "y", "YES", " true ", "t"] {
            XCTAssertEqual(StoredFlag.parse(spelling), .recorded(true), spelling)
        }
        for spelling in ["0", "n", "No", "false", "F"] {
            XCTAssertEqual(StoredFlag.parse(spelling), .recorded(false), spelling)
        }
        XCTAssertEqual(StoredFlag.parse("maybe"), .unreadable)
        XCTAssertEqual(StoredFlag.parse(["not": "a boolean"]), .unreadable)
        XCTAssertEqual(StoredFlag.parse(Data([1])), .unreadable)
    }

    func testMalformedFileValueIsUnreadable() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: [optOutKey: ["not": "a boolean"]], format: .binary, options: 0)
        try data.write(to: url)

        let backing = PlistFileKeyValueStore(url: url)

        XCTAssertEqual(backing.storedFlag(forKey: optOutKey), .unreadable)
        XCTAssertTrue(SettingsStore(backing: backing).providerSetupOptedOut)
    }

    func testPreferenceDomainNamesArePinned() {
        XCTAssertEqual(PreferenceDomains.appBundle, "de.yannik.AISessionMonitor")
        XCTAssertEqual(PreferenceDomains.commandLineToolLegacy, "aism")
        XCTAssertNotEqual(PreferenceDomains.appBundle, PreferenceDomains.commandLineToolLegacy)
    }

    // MARK: Preference domain resolution

    /// The release blocker: inside the packaged bundle (and in the CLI that
    /// ships as the same executable) the product domain IS the process' own
    /// bundle identifier, and `UserDefaults(suiteName:)` refuses exactly that.
    /// Every preference then read as `.unreadable`.
    func testForeignSuiteNameRuleIsRealAndNotAssumed() throws {
        let ownIdentifier = try XCTUnwrap(Bundle.main.bundleIdentifier)
        XCTAssertNil(
            UserDefaults(suiteName: ownIdentifier),
            "Foundation must keep refusing the caller's own bundle identifier")
    }

    func testTheBundledAppAddressesItsOwnDomainThroughStandardDefaults() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: PreferenceDomains.appBundle),
            .standardDomain)
    }

    func testADevelopmentBinaryWithoutABundleIdentifierNamesTheProductSuite() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(requested: nil, ownBundleIdentifier: nil),
            .suite(PreferenceDomains.appBundle))
    }

    /// A differently identified bundle (the packaging fixture, for instance)
    /// still records into the ONE product domain rather than its own.
    func testAForeignBundleIdentifierStillNamesTheProductSuite() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: nil,
                ownBundleIdentifier: "de.yannik.AISessionMonitor.fixture"),
            .suite(PreferenceDomains.appBundle))
    }

    // MARK: Environment domain (E1)

    private var developmentPaths: EnvironmentPaths {
        EnvironmentPaths.development(home: URL(fileURLWithPath: "/Users/fixture"))
    }
    private var developmentDomain: String { developmentPaths.preferencesDomain }

    /// The bundled development app owns the `.dev` domain, so it reaches it
    /// through `.standard`, exactly as the production bundle does with its own.
    func testTheDevelopmentBundleAddressesTheDevelopmentDomainThroughStandardDefaults() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: developmentDomain,
                productDomain: developmentDomain),
            .standardDomain)
    }

    /// An unbundled development binary and any foreign bundle name the
    /// development domain as a suite; the production domain is never touched.
    func testAForeignOrMissingIdentifierNamesTheDevelopmentSuite() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: nil, productDomain: developmentDomain),
            .suite("de.yannik.AISessionMonitor.dev"))
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: PreferenceDomains.appBundle,
                productDomain: developmentDomain),
            .suite("de.yannik.AISessionMonitor.dev"),
            "the production identifier is foreign to a development domain")
    }

    /// The default parameter keeps every existing caller on the production
    /// domain, byte for byte.
    func testTheProductDomainParameterDefaultsToProduction() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(requested: nil, ownBundleIdentifier: nil),
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: nil, productDomain: PreferenceDomains.appBundle))
    }

    /// A development store records into the `.dev` domain and consults no
    /// legacy domain: the opened names are observed through the injected
    /// closure, which never opens a real suite.
    func testADevelopmentStoreOpensOnlyTheDevelopmentDomain() throws {
        var opened: [String] = []
        let dev = FlagKeyValueStore()
        let paths = developmentPaths

        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain,
            legacyDomain: paths.legacyPreferencesDomain,
            defaults: { name in
                opened.append(name); return dev
            },
            standardDefaults: {
                XCTFail("an unbundled binary must not use the standard domain"); return FlagKeyValueStore()
            })

        XCTAssertEqual(opened, ["de.yannik.AISessionMonitor.dev"])
        XCTAssertEqual(resolved.recordingDomainName, "de.yannik.AISessionMonitor.dev")
        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.legacyDomainNames, [])
        // No legacy domain means no missing evidence: the union is just the
        // development domain, and an unrecorded opt-out reads as unrecorded.
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unrecorded)
        resolved.store.hotkeySpec = "cmd+shift+k"
        XCTAssertEqual(
            dev.strings["de.yannik.AISessionMonitor.hotkeySpec"], "cmd+shift+k",
            "keys keep their prefix inside the development domain")
    }

    /// With the environment's file default, an unbundled development process
    /// (no bundle identifier) records into that plist file and opens no
    /// cfprefsd domain at all, neither the product's nor a legacy one.
    func testAnUnbundledDevelopmentProcessRecordsIntoTheFileUnderTheDataRoot() throws {
        let paths = developmentPaths
        let file = try XCTUnwrap(paths.unbundledPreferencesFile)
        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain,
            legacyDomain: paths.legacyPreferencesDomain,
            unbundledPreferencesFile: file,
            defaults: { name in
                XCTFail("opened cfprefsd domain \(name)"); return nil
            },
            standardDefaults: {
                XCTFail("opened the standard domain"); return FlagKeyValueStore()
            })
        XCTAssertEqual(resolved.recordingDomainName, file.path)
        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.legacyDomainNames, [])
    }

    /// A foreign bundle (an XCTest runner, the packaging fixture) is not the
    /// product either and takes the same file.
    func testAForeignBundleUnderTheDevelopmentDomainTakesTheFile() throws {
        let paths = developmentPaths
        let file = try XCTUnwrap(paths.unbundledPreferencesFile)
        let resolved = SettingsStore.persisted(
            requestedSuite: nil, legacySuite: nil,
            ownBundleIdentifier: "com.apple.dt.xctest.tool",
            productDomain: paths.preferencesDomain, legacyDomain: nil,
            unbundledPreferencesFile: file,
            defaults: { name in
                XCTFail("opened cfprefsd domain \(name)"); return nil
            },
            standardDefaults: {
                XCTFail("opened the standard domain"); return FlagKeyValueStore()
            })
        XCTAssertEqual(resolved.recordingDomainName, file.path)
    }

    /// The bundled development app owns its domain and ignores the file
    /// default: `.standard`, no legacy domain, no file.
    func testTheBundledDevelopmentAppIgnoresTheFileDefault() throws {
        let paths = developmentPaths
        let stand = FlagKeyValueStore()
        let resolved = SettingsStore.persisted(
            requestedSuite: nil, legacySuite: nil,
            ownBundleIdentifier: paths.bundleIdentifier,
            productDomain: paths.preferencesDomain, legacyDomain: nil,
            unbundledPreferencesFile: try XCTUnwrap(paths.unbundledPreferencesFile),
            defaults: { name in
                XCTFail("opened cfprefsd domain \(name)"); return nil
            },
            standardDefaults: { stand })
        XCTAssertEqual(resolved.recordingDomainName, "de.yannik.AISessionMonitor.dev")
        XCTAssertTrue(resolved.recordingDomainAvailable)
    }

    /// Explicit preference flags win over the environment's file default,
    /// including G's refusals.
    func testExplicitPreferenceFlagsWinOverTheFileDefault() throws {
        let paths = developmentPaths
        let file = try XCTUnwrap(paths.unbundledPreferencesFile)
        let explicit = URL(fileURLWithPath: "/tmp/aism-e1-explicit/prefs.plist")
        let byFile = SettingsStore.persisted(
            requestedSuite: nil, legacySuite: nil, requestedFile: explicit,
            ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain, legacyDomain: nil,
            unbundledPreferencesFile: file)
        XCTAssertEqual(byFile.recordingDomainName, explicit.path)

        var opened: [String] = []
        let bySuite = SettingsStore.persisted(
            requestedSuite: "aism.sandbox.e1-explicit-suite", legacySuite: nil,
            ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain, legacyDomain: nil,
            unbundledPreferencesFile: file,
            defaults: { name in
                opened.append(name); return FlagKeyValueStore()
            })
        XCTAssertEqual(opened, ["aism.sandbox.e1-explicit-suite"])
        XCTAssertEqual(bySuite.recordingDomainName, "aism.sandbox.e1-explicit-suite")

        let refused = SettingsStore.persisted(
            requestedSuite: "de.yannik.AISessionMonitor.dev", legacySuite: nil,
            ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain, legacyDomain: nil,
            unbundledPreferencesFile: file,
            defaults: { _ in
                XCTFail("nothing may open"); return nil
            })
        XCTAssertFalse(refused.recordingDomainAvailable)
    }

    /// Production passes no file default, so a production process without
    /// an identifier still resolves exactly as before.
    func testProductionPassesNoFileDefault() {
        XCTAssertNil(EnvironmentPaths.production(home: URL(fileURLWithPath: "/Users/fixture")).unbundledPreferencesFile)
    }

    /// The bundled development app: `.standard` for the recording domain,
    /// still no legacy domain.
    func testTheBundledDevelopmentAppRecordsIntoItsStandardDomainWithoutLegacy() {
        var opened: [String] = []
        let stand = FlagKeyValueStore()
        let paths = developmentPaths

        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            ownBundleIdentifier: paths.bundleIdentifier,
            productDomain: paths.preferencesDomain,
            legacyDomain: paths.legacyPreferencesDomain,
            defaults: { name in
                opened.append(name); return nil
            },
            standardDefaults: { stand })

        XCTAssertEqual(opened, [])
        XCTAssertEqual(resolved.recordingDomainName, "de.yannik.AISessionMonitor.dev")
        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.legacyDomainNames, [])
    }

    /// The production profile resolves exactly as the parameterless call did
    /// before E1: the production domain plus the legacy `aism` union.
    func testTheProductionProfileResolvesLikeTheDefaults() {
        var openedDefault: [String] = []
        var openedProfile: [String] = []
        let paths = EnvironmentPaths.production(home: URL(fileURLWithPath: "/Users/fixture"))
        let byDefault = SettingsStore.persisted(
            requestedSuite: nil, legacySuite: nil, ownBundleIdentifier: nil,
            defaults: { name in
                openedDefault.append(name); return nil
            },
            standardDefaults: { FlagKeyValueStore() })
        let byProfile = SettingsStore.persisted(
            requestedSuite: nil, legacySuite: nil, ownBundleIdentifier: nil,
            productDomain: paths.preferencesDomain, legacyDomain: paths.legacyPreferencesDomain,
            defaults: { name in
                openedProfile.append(name); return nil
            },
            standardDefaults: { FlagKeyValueStore() })
        XCTAssertEqual(openedDefault, ["de.yannik.AISessionMonitor", "aism"])
        XCTAssertEqual(openedProfile, openedDefault)
        XCTAssertEqual(byProfile.recordingDomainName, byDefault.recordingDomainName)
        XCTAssertEqual(byProfile.legacyDomainNames, byDefault.legacyDomainNames)
    }

    /// G's fail-closed rules do not care which product domain is in force: a
    /// non-sandbox suite is refused under the development domain too.
    func testTheSandboxRulesStillApplyUnderTheDevelopmentDomain() {
        let resolved = SettingsStore.persisted(
            requestedSuite: "de.yannik.AISessionMonitor.dev",
            legacySuite: nil,
            ownBundleIdentifier: nil,
            productDomain: developmentDomain,
            legacyDomain: nil,
            defaults: { _ in
                XCTFail("nothing may open"); return nil
            },
            standardDefaults: {
                XCTFail("nothing may open"); return FlagKeyValueStore()
            })
        XCTAssertFalse(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unreadable)
    }

    // MARK: Hotkey default per environment

    func testTheHotkeyDefaultFollowsTheEnvironment() {
        let (store, backing) = self.store()
        XCTAssertEqual(store.effectiveHotkey(), .defaultToggle)
        XCTAssertEqual(store.effectiveHotkey(defaultEnabled: true), .defaultToggle)
        XCTAssertNil(
            store.effectiveHotkey(defaultEnabled: false),
            "development binds no chord until the user records one")

        backing.strings["de.yannik.AISessionMonitor.hotkeySpec"] = "cmd+shift+k"
        XCTAssertEqual(store.effectiveHotkey(defaultEnabled: false), try HotkeyConfig.parse("cmd+shift+k"))

        backing.strings["de.yannik.AISessionMonitor.hotkeySpec"] = "not a chord"
        XCTAssertEqual(store.effectiveHotkey(defaultEnabled: true), .defaultToggle)
        XCTAssertNil(
            store.effectiveHotkey(defaultEnabled: false),
            "a corrupt spec degrades to the environment's default, which is none")

        backing.bools["de.yannik.AISessionMonitor.hotkeyDisabled"] = true
        XCTAssertNil(store.effectiveHotkey(defaultEnabled: true))
    }

    /// An explicitly named suite is never folded into `.standard`, not even
    /// when it names the caller's own domain: an isolated acceptance run must
    /// fail closed instead of writing into the machine's real preferences.
    func testAnExplicitSuiteIsNeverFoldedIntoTheStandardDomain() {
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: "NSGlobalDomain",
                ownBundleIdentifier: PreferenceDomains.appBundle),
            .suite("NSGlobalDomain"))
        XCTAssertEqual(
            PreferenceDomainPolicy.resolve(
                requested: PreferenceDomains.appBundle,
                ownBundleIdentifier: PreferenceDomains.appBundle),
            .suite(PreferenceDomains.appBundle))
    }

    func testAnUnopenableExplicitSuiteStaysFailClosed() {
        let resolved = SettingsStore.persisted(
            requestedSuite: "NSGlobalDomain",
            legacySuite: nil,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { _ in nil },
            standardDefaults: {
                XCTFail("standard domain must not be used"); return FlagKeyValueStore()
            })

        XCTAssertFalse(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.recordingDomainName, "NSGlobalDomain")
        XCTAssertEqual(
            resolved.store.providerSetupOptOutEvidence, .unreadable)
        XCTAssertTrue(resolved.store.providerSetupOptedOut)
    }

    /// Foundation itself refuses `NSGlobalDomain` as a suite name, which is
    /// why the production `defaults` closure yields nil above. Checking that
    /// opens no domain and writes no file.
    func testFoundationRefusesTheGlobalDomainAsASuite() {
        XCTAssertNil(SettingsStore.userDefaultsSuite("NSGlobalDomain"))
    }

    /// The bundled app's store must be usable, which is precisely what the
    /// blocker broke. The standard domain is injected so the test never writes
    /// into the machine's real preferences.
    func testTheBundledAppGetsAWritableStoreForItsOwnDomain() throws {
        let stand = FlagKeyValueStore()
        let legacy = FlagKeyValueStore()
        var opened: [String] = []

        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                opened.append(name)
                // Only the legacy CLI domain is ever opened by name here; the
                // product domain must come from `.standard`.
                return name == PreferenceDomains.commandLineToolLegacy ? legacy : nil
            },
            standardDefaults: { stand })

        XCTAssertEqual(opened, [PreferenceDomains.commandLineToolLegacy])
        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.recordingDomainName, PreferenceDomains.appBundle)
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unrecorded)
        XCTAssertFalse(resolved.store.providerSetupOptedOut)
        resolved.store.hotkeySpec = "cmd+shift+k"
        XCTAssertEqual(resolved.store.hotkeySpec, "cmd+shift+k")
        XCTAssertEqual(stand.strings["de.yannik.AISessionMonitor.hotkeySpec"], "cmd+shift+k")
    }

    /// The bundled app must consult the same legacy CLI domain a development
    /// build does; the fix must not quietly drop that union.
    func testTheProductDomainStillUnionsTheLegacyCLIDomain() {
        var opened: [String] = []
        let stand = FlagKeyValueStore()
        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                opened.append(name); return nil
            },
            standardDefaults: { stand })

        XCTAssertEqual(opened, [PreferenceDomains.commandLineToolLegacy])
        // An unopenable legacy domain is missing evidence, so the union stays
        // fail-closed even though the recording domain itself is fine.
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unreadable)
    }

    /// An isolated run that names only the recording suite must not read the
    /// machine's real legacy domain.
    func testAnIsolatedSuiteConsultsNoLegacyDomain() throws {
        let suite = "aism.sandbox.\(UUID().uuidString)"
        var opened: [String] = []
        let resolved = SettingsStore.persisted(
            requestedSuite: suite,
            legacySuite: nil,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                opened.append(name); return FlagKeyValueStore()
            },
            standardDefaults: {
                XCTFail("standard domain must not be used"); return FlagKeyValueStore()
            })

        XCTAssertEqual(opened, [suite])
        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidencePerDomain, [.unrecorded])
    }

    /// A named legacy stand-in is consulted in addition to the named suite.
    func testAnIsolatedRunMayNameItsOwnLegacyStandIn() throws {
        let suite = "aism.sandbox.\(UUID().uuidString)"
        let legacyName = "aism.sandbox.\(UUID().uuidString)"
        let legacy = FlagKeyValueStore()
        legacy.setBool(true, forKey: optOutKey)
        let domains: [String: FlagKeyValueStore] = [suite: FlagKeyValueStore(), legacyName: legacy]

        let resolved = SettingsStore.persisted(
            requestedSuite: suite,
            legacySuite: legacyName,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { domains[$0] },
            standardDefaults: {
                XCTFail("standard domain must not be used"); return FlagKeyValueStore()
            })

        XCTAssertEqual(
            resolved.store.providerSetupOptOutEvidencePerDomain,
            [.unrecorded, .recorded(true)])
        XCTAssertTrue(resolved.store.providerSetupOptedOut)
    }

    // MARK: Preference files

    func testAPreferencesFileRecordsIntoThatFileOnly() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("prefs.plist")
        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            requestedFile: file,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                XCTFail("no suite may be opened: \(name)"); return nil
            },
            standardDefaults: {
                XCTFail("standard domain must not be used"); return FlagKeyValueStore()
            })

        XCTAssertTrue(resolved.recordingDomainAvailable)
        XCTAssertEqual(resolved.recordingDomainName, file.path)
        XCTAssertEqual(resolved.legacyDomainNames, [])
        XCTAssertEqual(resolved.store.providerSetupOptOutEvidencePerDomain, [.unrecorded])

        try resolved.store.recordProviderSetupOptOut()

        let values = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: file), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(values[optOutKey] as? Bool, true)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path), ["prefs.plist"])
    }

    func testALegacyPreferencesFileIsUnionedWithTheRecordingFile() throws {
        let directory = try temporaryDirectory()
        let legacyFile = directory.appendingPathComponent("legacy.plist")
        PlistFileKeyValueStore(url: legacyFile).setBool(true, forKey: optOutKey)

        let resolved = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            requestedFile: directory.appendingPathComponent("prefs.plist"),
            legacyFile: legacyFile,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                XCTFail("no suite may be opened: \(name)"); return nil
            })

        XCTAssertEqual(resolved.legacyDomainNames, [legacyFile.path])
        XCTAssertEqual(
            resolved.store.providerSetupOptOutEvidencePerDomain,
            [.unrecorded, .recorded(true)])
        XCTAssertTrue(resolved.store.providerSetupOptedOut)
    }

    func testAFileMixedWithASuiteOrAloneAsLegacyFailsClosed() throws {
        let directory = try temporaryDirectory()
        let file = directory.appendingPathComponent("prefs.plist")
        let mixed = SettingsStore.persisted(
            requestedSuite: "aism.sandbox.0123abcd",
            legacySuite: nil,
            requestedFile: file,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                XCTFail("no suite may be opened: \(name)"); return nil
            })
        let legacyOnly = SettingsStore.persisted(
            requestedSuite: nil,
            legacySuite: nil,
            legacyFile: file,
            ownBundleIdentifier: PreferenceDomains.appBundle,
            defaults: { name in
                XCTFail("no suite may be opened: \(name)"); return nil
            })

        for resolved in [mixed, legacyOnly] {
            XCTAssertFalse(resolved.recordingDomainAvailable)
            XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unreadable)
            XCTAssertThrowsError(try resolved.store.recordProviderSetupOptOut())
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Sandbox enforcement at the store

    /// A caller that builds the store directly (the app through `AppConfig`,
    /// an in-process test) gets the same name rule as the CLI: a suite outside
    /// `aism.sandbox.` is never opened, so it can never become a file in
    /// `~/Library/Preferences`.
    func testAnExplicitSuiteOutsideTheSandboxIsNeverOpened() {
        for name in [
            "AISM.NavigationE2E.0123abcd", "de.yannik.AISessionMonitor",
            "de.yannik.AISessionMonitor.dev", "aism", "NSGlobalDomain", "aism.sandbox.x",
        ] {
            let resolved = SettingsStore.persisted(
                requestedSuite: name,
                legacySuite: nil,
                ownBundleIdentifier: nil,
                defaults: { opened in
                    XCTFail("\(opened) must not be opened"); return FlagKeyValueStore()
                },
                standardDefaults: {
                    XCTFail("standard domain must not be used"); return FlagKeyValueStore()
                })

            XCTAssertFalse(resolved.recordingDomainAvailable, name)
            XCTAssertEqual(resolved.recordingDomainName, name)
            XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unreadable, name)
            XCTAssertThrowsError(try resolved.store.recordProviderSetupOptOut(), name)
        }
    }

    /// An explicit legacy suite must be a sandbox name and needs a recording
    /// suite; without one the run would record into the real product domain.
    func testAnExplicitLegacySuiteIsCheckedAndNeedsARecordingSuite() {
        let cases: [(requested: String?, legacy: String)] = [
            (nil, "aism.sandbox.0123abcd"),
            ("aism.sandbox.0123abcd", "aism"),
            ("aism.sandbox.0123abcd", "AISM.NavigationE2E.legacy01"),
        ]
        for (requested, legacy) in cases {
            let resolved = SettingsStore.persisted(
                requestedSuite: requested,
                legacySuite: legacy,
                ownBundleIdentifier: PreferenceDomains.appBundle,
                defaults: { opened in
                    XCTFail("\(opened) must not be opened"); return FlagKeyValueStore()
                },
                standardDefaults: {
                    XCTFail("standard domain must not be used"); return FlagKeyValueStore()
                })

            XCTAssertFalse(resolved.recordingDomainAvailable, legacy)
            XCTAssertEqual(resolved.store.providerSetupOptOutEvidence, .unreadable, legacy)
            XCTAssertThrowsError(try resolved.store.recordProviderSetupOptOut(), legacy)
        }
    }

    /// A file named after a protected domain is refused at the store too, and
    /// nothing is created.
    func testAProtectedPreferencesFileIsRefusedAtTheStore() throws {
        let directory = try temporaryDirectory()
        for name in ["de.yannik.AISessionMonitor.plist", "aism.plist", "NSGlobalDomain.plist"] {
            let file = directory.appendingPathComponent(name)
            for (requested, legacy) in [(file, nil), (directory.appendingPathComponent("p.plist"), file)] {
                let resolved = SettingsStore.persisted(
                    requestedSuite: nil,
                    legacySuite: nil,
                    requestedFile: requested,
                    legacyFile: legacy,
                    ownBundleIdentifier: PreferenceDomains.appBundle,
                    defaults: { opened in
                        XCTFail("\(opened) must not be opened"); return nil
                    })

                XCTAssertFalse(resolved.recordingDomainAvailable, name)
                XCTAssertThrowsError(try resolved.store.recordProviderSetupOptOut(), name)
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testPreferenceFilesUnderAHomesPreferencesDirectoryAreRefused() throws {
        let home = try temporaryDirectory()
        let preferences = home.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        XCTAssertFalse(
            PreferenceSandbox.isAllowedPreferencesFile(
                preferences.appendingPathComponent("prefs.plist"), homes: [home]))
        XCTAssertFalse(
            PreferenceSandbox.isAllowedPreferencesFile(
                URL(fileURLWithPath: home.path + "/Library/x/../Preferences/prefs.plist"), homes: [home]))
        XCTAssertTrue(
            PreferenceSandbox.isAllowedPreferencesFile(
                home.appendingPathComponent("prefs.plist"), homes: [home]))
        XCTAssertFalse(
            PreferenceSandbox.isAllowedPreferencesFile(
                URL(string: "https://example.invalid/prefs.plist")!, homes: [home]))
    }

    // MARK: Usage account mode

    func testUsageAccountModeDefaultsToAuto() {
        let (store, _) = self.store()
        XCTAssertEqual(store.usageAccountMode(for: "claude-code"), .auto)
        XCTAssertEqual(store.usageAccountMode(for: "codex"), .auto)
    }

    func testUsageAccountModeRoundTripsPerProvider() {
        let (store, _) = self.store()
        store.setUsageAccountMode(.api, for: "claude-code")
        store.setUsageAccountMode(.subscription, for: "codex")
        XCTAssertEqual(store.usageAccountMode(for: "claude-code"), .api)
        XCTAssertEqual(store.usageAccountMode(for: "codex"), .subscription)
        // Unrelated providers stay independent.
        XCTAssertEqual(store.usageAccountMode(for: "grok"), .auto)
    }

    func testCorruptUsageAccountModeFallsBackToAuto() {
        let (store, backing) = self.store()
        backing.setString("nonsense", forKey: SettingsStore.usageAccountModeKey("codex"))
        XCTAssertEqual(store.usageAccountMode(for: "codex"), .auto)
    }

    // MARK: Account instances (plan P8a)

    func testMissingRegistryMeansOnlyInstanceOne() {
        let (store, backing) = self.store()
        XCTAssertEqual(store.accountInstances, .empty)
        XCTAssertEqual(store.accountInstances.instances(of: "claude"), [])
        XCTAssertNil(backing.string(forKey: SettingsStore.accountInstancesKey))
    }

    func testRegistryRoundTripsAsVersionedJSON() throws {
        let (store, backing) = self.store()
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let codex2 = try XCTUnwrap(AccountInstanceID(provider: "codex", number: 2))
        let registry = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(
                instance: codex2, label: "Arbeit", rootPath: "/tmp/codex-2",
                origin: .adopted),
            AccountInstanceRecord(
                instance: claude2, label: "Privat", rootPath: "/tmp/claude-2",
                origin: .createdByAISM),
        ])
        store.setAccountInstances(registry)
        XCTAssertEqual(store.accountInstances, registry)
        XCTAssertEqual(store.accountInstances.version, AccountInstanceRegistry.currentVersion)
        XCTAssertEqual(
            store.accountInstances.instances(of: "claude").map(\.instance.rawValue),
            ["claude@2"])
        let raw = try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey))
        XCTAssertTrue(raw.contains("\"version\":1"), raw)
        XCTAssertTrue(raw.hasPrefix("{\"instances\":["), raw)
    }

    func testCorruptRegistryFailsClosedAndKeepsTheBytes() {
        let (store, backing) = self.store()
        for raw in [
            "", "nonsense", "{\"version\":1}", "[]",
            "{\"version\":1,\"instances\":[{\"instance\":{\"provider\":\"claude\",\"number\":1},\"label\":\"x\",\"origin\":\"adopted\"}]}",
            "{\"version\":1,\"instances\":[{\"instance\":{\"provider\":\"claude\",\"number\":2},\"label\":\"x\",\"origin\":\"adopted\"},{\"instance\":{\"provider\":\"claude\",\"number\":2},\"label\":\"y\",\"origin\":\"adopted\"}]}",
            "{\"version\":1,\"instances\":[{\"instance\":{\"provider\":\"claude\",\"number\":2},\"label\":\"x\",\"origin\":\"stolen\"}]}",
            "{\"version\":0,\"instances\":[]}",
        ] {
            backing.setString(raw, forKey: SettingsStore.accountInstancesKey)
            XCTAssertEqual(store.accountInstances, .empty, raw)
            XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), raw)
        }
    }

    func testNewerRegistryVersionReadsAsEmptyWithoutBeingRewritten() {
        let (store, backing) = self.store()
        let newer =
            "{\"version\":2,\"instances\":[{\"instance\":{\"provider\":\"claude\",\"number\":2},\"label\":\"x\",\"origin\":\"adopted\",\"future\":true}]}"
        backing.setString(newer, forKey: SettingsStore.accountInstancesKey)
        XCTAssertEqual(store.accountInstances, .empty)
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), newer)
    }

    /// The Claude ACCOUNT ("claude") stores its mode under the CLIENT key
    /// ("claude-code"), as it always has (review F1): instance 1 reads the
    /// existing key byte for byte, instance 2 gets `claude-code@2`.
    func testUsageAccountModeOfAnInstanceUsesTheClientProviderKey() throws {
        let (store, backing) = self.store()
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        let first = AccountInstanceID.first(claude.id)
        XCTAssertEqual(first.rawValue, "claude")

        backing.setString("api", forKey: "de.yannik.AISessionMonitor.usageAccountMode.claude-code")
        XCTAssertEqual(store.usageAccountMode(for: claude, instance: first), .api)
        XCTAssertTrue(store.setUsageAccountMode(.subscription, for: claude, instance: first))
        XCTAssertEqual(store.usageAccountMode(for: "claude-code"), .subscription)
        XCTAssertEqual(
            backing.string(forKey: SettingsStore.usageAccountModeKey("claude-code")),
            "subscription")
        XCTAssertNil(backing.string(forKey: SettingsStore.usageAccountModeKey("claude")))

        let second = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        XCTAssertEqual(store.usageAccountMode(for: claude, instance: second), .auto)
        XCTAssertTrue(store.setUsageAccountMode(.api, for: claude, instance: second))
        XCTAssertEqual(store.usageAccountMode(for: claude, instance: second), .api)
        XCTAssertEqual(store.usageAccountMode(for: claude, instance: first), .subscription)
        XCTAssertEqual(
            backing.string(forKey: SettingsStore.usageAccountModeKey("claude-code@2")),
            "api")
    }

    func testUsageAccountModeNeedsAClientAndTheMatchingAccount() throws {
        let (store, backing) = self.store()
        let openrouter = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "openrouter"))
        XCTAssertNil(openrouter.clientProviderID)
        XCTAssertFalse(store.setUsageAccountMode(.api, for: openrouter, instance: .first("openrouter")))
        XCTAssertEqual(store.usageAccountMode(for: openrouter, instance: .first("openrouter")), .auto)
        XCTAssertNil(backing.string(forKey: SettingsStore.usageAccountModeKey("openrouter")))
        let claude = try XCTUnwrap(UsageAccountCatalog.descriptor(id: "claude"))
        XCTAssertFalse(store.setUsageAccountMode(.api, for: claude, instance: .first("codex")))
        XCTAssertNil(backing.string(forKey: SettingsStore.usageAccountModeKey("codex")))
        XCTAssertNil(backing.string(forKey: SettingsStore.usageAccountModeKey("claude-code")))
    }

    // MARK: Registry records against the catalog (review P8a r1, finding 2)

    private func registryJSON(_ records: [(provider: String, number: Int, root: String?, origin: String)]) -> String {
        let items = records.map { record -> String in
            let root = record.root.map { "\"rootPath\":\"\($0)\"," } ?? ""
            return "{\"instance\":{\"provider\":\"\(record.provider)\",\"number\":\(record.number)},"
                + root + "\"label\":\"x\",\"origin\":\"\(record.origin)\"}"
        }
        return "{\"version\":1,\"instances\":[" + items.joined(separator: ",") + "]}"
    }

    private func decodedInstances(_ raw: String) -> [String] {
        let (store, backing) = self.store()
        backing.setString(raw, forKey: SettingsStore.accountInstancesKey)
        let decoded = store.accountInstances.instances.map(\.instance.rawValue)
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), raw, "bytes rewritten")
        return decoded
    }

    func testRecordOfAnUnknownProviderIsDropped() {
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("gpt", 2, "/tmp/gpt-2", "adopted")
                ])), [])
    }

    func testRecordOfAProviderWithoutInstanceSupportIsDropped() {
        XCTAssertEqual(UsageAccountCatalog.descriptor(id: "mistral")?.instanceSupport.allowsFurtherInstances, false)
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("mistral", 2, "/tmp/mistral-2", "adopted"),
                    ("kilo", 2, nil, "adopted"),
                ])), [])
    }

    func testSignInRootRecordNeedsAnAbsoluteRootWithoutParentHops() {
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, nil, "adopted")])), [])
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, "tmp/codex-2", "adopted")])), [])
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, "/tmp/../etc/codex", "adopted")])), [])
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, "/", "adopted")])), [])
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, "/tmp/codex-2", "adopted")])), ["codex@2"])
        XCTAssertEqual(decodedInstances(registryJSON([("codex", 2, "/tmp/codex..2/x", "adopted")])), ["codex@2"])
    }

    func testKeyOnlyRecordMustNotCarryARoot() {
        XCTAssertEqual(decodedInstances(registryJSON([("deepseek", 2, "/tmp/deepseek-2", "adopted")])), [])
        XCTAssertEqual(decodedInstances(registryJSON([("deepseek", 2, nil, "createdByAISM")])), ["deepseek@2"])
    }

    /// P8a has no accounts container, so a `createdByAISM` root cannot be
    /// checked against one: the record is kept, and its root is never
    /// removable until P8b defines the container.
    func testCreatedByAISMRootIsKeptButNeverRemovable() throws {
        let (store, backing) = self.store()
        backing.setString(
            registryJSON([
                ("claude", 2, "/tmp/claude-2", "createdByAISM"),
                ("grok", 3, "/tmp/grok-3", "adopted"),
            ]),
            forKey: SettingsStore.accountInstancesKey)
        let records = store.accountInstances.instances
        XCTAssertEqual(records.map(\.instance.rawValue), ["claude@2", "grok@3"])
        XCTAssertEqual(records.map(\.origin), [.createdByAISM, .adopted])
        XCTAssertFalse(records.contains { $0.isRootRemovable })
    }

    func testAValidRecordSurvivesNextToADroppedOne() {
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("gemini", 2, "/tmp/gemini-2", "adopted"),
                    ("claude", 2, "/tmp/claude-2", "adopted"),
                    ("codex", 2, "relative", "adopted"),
                    ("mimo", 2, "/tmp/mimo-2", "createdByAISM"),
                    ("grok", 2, "/tmp/grok-2", "createdByAISM"),
                ])), ["claude@2", "mimo@2", "grok@2"])
    }

    // MARK: Root collisions and the write guard (review P8a r2, findings 2 and 3)

    func testRecordsSharingARootAreBothDroppedAndOthersSurvive() {
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, "/tmp/codex-shared", "adopted"),
                    ("codex", 3, "/tmp/codex-shared/", "adopted"),
                    ("codex", 4, "/tmp/codex-4", "adopted"),
                ])), ["codex@4"])
        // The same root under another provider is not a collision.
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, "/tmp/shared", "adopted"),
                    ("claude", 2, "/tmp/shared", "adopted"),
                ])), ["codex@2", "claude@2"])
    }

    func testWriteIsRefusedWhileANewerDocumentIsStored() throws {
        let (store, backing) = self.store()
        let newer = "{\"version\":2,\"future\":{\"x\":1}}"
        backing.setString(newer, forKey: SettingsStore.accountInstancesKey)
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let registry = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(instance: claude2, label: "x", rootPath: "/tmp/claude-2", origin: .adopted)
        ])
        XCTAssertFalse(store.setAccountInstances(registry))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), newer)
    }

    func testWriteKeepsRecordsTheReaderDropped() throws {
        let (store, backing) = self.store()
        let stored = registryJSON([("gemini", 2, "/tmp/gemini-2", "adopted")])
        backing.setString(stored, forKey: SettingsStore.accountInstancesKey)
        XCTAssertEqual(store.accountInstances.instances, [])
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let added = AccountInstanceRecord(
            instance: claude2, label: "Privat", rootPath: "/tmp/claude-2",
            origin: .adopted)
        XCTAssertTrue(store.setAccountInstances(AccountInstanceRegistry(instances: [added])))
        XCTAssertEqual(store.accountInstances.instances, [added])
        let raw = try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey))
        XCTAssertTrue(raw.contains("\"provider\":\"gemini\""), raw)
        let written = try XCTUnwrap(AccountInstanceRegistry.decodeStructure(raw))
        XCTAssertEqual(written.instances.map(\.instance.rawValue), ["claude@2", "gemini@2"])
        XCTAssertEqual(written.instances.last?.rootPath, "/tmp/gemini-2")
        XCTAssertTrue(raw.contains("\"version\":1"), raw)
        // The invisible record stays invisible to the reader and survives a second write.
        XCTAssertTrue(store.setAccountInstances(.empty))
        XCTAssertEqual(store.accountInstances.instances, [])
        XCTAssertTrue(
            try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey))
                .contains("\"provider\":\"gemini\""))
    }

    func testWriteOverwritesOnlyWhatIsNotJSON() throws {
        let (store, backing) = self.store()
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let added = AccountInstanceRecord(
            instance: claude2, label: "x", rootPath: "/tmp/claude-2",
            origin: .adopted)
        let registry = AccountInstanceRegistry(instances: [added])

        backing.setString("nonsense", forKey: SettingsStore.accountInstancesKey)
        XCTAssertTrue(store.setAccountInstances(registry))
        XCTAssertEqual(store.accountInstances.instances, [added])
        XCTAssertFalse(
            try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey))
                .contains("nonsense"))

        // Version 1 JSON this build cannot read (unknown origin) stays put.
        let unknownOrigin = registryJSON([("claude", 3, "/tmp/claude-3", "borrowed")])
        backing.setString(unknownOrigin, forKey: SettingsStore.accountInstancesKey)
        XCTAssertEqual(store.accountInstances, .empty)
        XCTAssertFalse(store.setAccountInstances(registry))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), unknownOrigin)

        // JSON of another shape, or without a version, is JSON too.
        for raw in ["[]", "{\"instances\":[]}", "{\"version\":1}"] {
            backing.setString(raw, forKey: SettingsStore.accountInstancesKey)
            XCTAssertFalse(store.setAccountInstances(registry), raw)
            XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), raw)
        }
    }

    /// The writer never stores a document its reader rejects (review P8a
    /// r3, finding A).
    func testWriteRefusesADocumentTheReaderWouldReject() throws {
        let (store, backing) = self.store()
        let stored = registryJSON([("codex", 2, "/tmp/codex-2", "adopted")])
        backing.setString(stored, forKey: SettingsStore.accountInstancesKey)
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let valid = AccountInstanceRecord(
            instance: claude2, label: "x", rootPath: "/tmp/claude-2",
            origin: .adopted)

        let withFirst = AccountInstanceRegistry(instances: [
            valid,
            AccountInstanceRecord(instance: .first("claude"), label: "x", rootPath: nil, origin: .adopted),
        ])
        XCTAssertFalse(store.setAccountInstances(withFirst))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)

        let duplicate = AccountInstanceRegistry(instances: [
            valid,
            AccountInstanceRecord(instance: claude2, label: "y", rootPath: "/tmp/claude-2b", origin: .adopted),
        ])
        XCTAssertFalse(store.setAccountInstances(duplicate))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)

        // A valid write goes through; the visible codex@2 was deliberately
        // left out by the caller, so it is removed, not merged back.
        XCTAssertTrue(store.setAccountInstances(AccountInstanceRegistry(instances: [valid])))
        XCTAssertEqual(store.accountInstances.instances.map(\.instance.rawValue), ["claude@2"])
    }

    /// The caller's own records must survive the reader on the merged
    /// document (review P8a r4, finding 1): a root that collides with two
    /// records the reader already dropped, which the caller therefore
    /// cannot see, is refused and the stored bytes stay unchanged.
    func testWriteRefusesARecordThatCollidesWithInvisibleOnes() throws {
        let (store, backing) = self.store()
        let stored = registryJSON([
            ("codex", 2, "/tmp/shared", "adopted"),
            ("codex", 3, "/tmp/shared/", "adopted"),
        ])
        backing.setString(stored, forKey: SettingsStore.accountInstancesKey)
        XCTAssertEqual(store.accountInstances.instances, [], "both collide and stay invisible")

        let codex4 = try XCTUnwrap(AccountInstanceID(provider: "codex", number: 4))
        let colliding = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(instance: codex4, label: "four", rootPath: "/tmp/shared", origin: .adopted)
        ])
        XCTAssertFalse(store.setAccountInstances(colliding))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)

        // A root of its own goes through, and the invisible pair is kept.
        let separate = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(instance: codex4, label: "four", rootPath: "/tmp/codex-4", origin: .adopted)
        ])
        XCTAssertTrue(store.setAccountInstances(separate))
        XCTAssertEqual(store.accountInstances.instances.map(\.instance.rawValue), ["codex@4"])
        let written = try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey))
        XCTAssertEqual(
            try XCTUnwrap(AccountInstanceRegistry.decodeStructure(written))
                .instances.map(\.instance.rawValue).sorted(),
            ["codex@2", "codex@3", "codex@4"])
    }

    /// A caller record the catalog rejects is refused the same way.
    func testWriteRefusesACatalogInconsistentRecord() throws {
        let (store, backing) = self.store()
        let stored = registryJSON([("codex", 2, "/tmp/codex-2", "adopted")])
        backing.setString(stored, forKey: SettingsStore.accountInstancesKey)

        let gemini2 = try XCTUnwrap(AccountInstanceID(provider: "gemini", number: 2))
        let unsupported = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(instance: gemini2, label: "g", rootPath: "/tmp/gemini-2", origin: .adopted)
        ])
        XCTAssertFalse(store.setAccountInstances(unsupported))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)

        let deepseek2 = try XCTUnwrap(AccountInstanceID(provider: "deepseek", number: 2))
        let keyWithRoot = AccountInstanceRegistry(instances: [
            AccountInstanceRecord(instance: deepseek2, label: "d", rootPath: "/tmp/deepseek-2", origin: .adopted)
        ])
        XCTAssertFalse(store.setAccountInstances(keyWithRoot))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)

        // The key is absent: a refused write still writes nothing.
        let (fresh, freshBacking) = self.store()
        XCTAssertFalse(fresh.setAccountInstances(unsupported))
        XCTAssertNil(freshBacking.string(forKey: SettingsStore.accountInstancesKey))
    }

    /// A failing encoder refuses the write and keeps the stored bytes
    /// (review P8a r5, finding 3); the old fallback wrote an empty document.
    func testWriteRefusesWhenEncodingFails() throws {
        final class FailingEncoder: JSONEncoder, @unchecked Sendable {
            struct Failure: Error {}
            override func encode<T: Encodable>(_ value: T) throws -> Data { throw Failure() }
        }
        let (store, backing) = self.store()
        let stored = registryJSON([
            ("codex", 2, "/tmp/shared", "adopted"),
            ("codex", 3, "/tmp/shared/", "adopted"),
        ])
        backing.setString(stored, forKey: SettingsStore.accountInstancesKey)
        XCTAssertNil(AccountInstanceRegistry.empty.encoded(using: FailingEncoder()))
        XCTAssertFalse(store.setAccountInstances(.empty, encoder: FailingEncoder()))
        XCTAssertEqual(backing.string(forKey: SettingsStore.accountInstancesKey), stored)
        XCTAssertTrue(store.setAccountInstances(.empty))
        XCTAssertEqual(
            try XCTUnwrap(
                AccountInstanceRegistry.decodeStructure(
                    try XCTUnwrap(backing.string(forKey: SettingsStore.accountInstancesKey)))
            )
            .instances.map(\.instance.rawValue), ["codex@2", "codex@3"])
    }

    /// P8b: instance 1's default root (`~/.claude`, `~/.codex`, `~/.grok`,
    /// `~/.config/mimocode`) is blocked as a collision for added instances.
    func testP8bDefaultRootIsBlockedAsACollision() throws {
        let defaultRoot = NSHomeDirectory() + "/.claude"
        XCTAssertEqual(decodedInstances(registryJSON([("claude", 2, defaultRoot, "adopted")])), [])
        let (store, _) = self.store()
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        XCTAssertFalse(
            store.setAccountInstances(
                AccountInstanceRegistry(instances: [
                    AccountInstanceRecord(instance: claude2, label: "x", rootPath: defaultRoot, origin: .adopted)
                ])))
        XCTAssertEqual(store.accountInstances.instances, [])

        for (provider, suffix) in [
            ("codex", ".codex"), ("grok", ".grok"), ("mimo", ".config/mimocode"),
        ] {
            let root = NSHomeDirectory() + "/" + suffix
            XCTAssertEqual(decodedInstances(registryJSON([(provider, 2, root, "adopted")])), [], provider)
        }
    }

    /// P8b: label sanitization trims whitespace, caps length at 48 characters,
    /// and rejects empty strings or Unicode control characters.
    func testLabelSanitizationTrimsCapsLengthAndRejectsControlCharacters() {
        XCTAssertEqual(AccountInstanceRecord.sanitizedLabel("  Arbeit  "), "Arbeit")
        XCTAssertEqual(
            AccountInstanceRecord.sanitizedLabel(String(repeating: "a", count: 48))?.count, 48)
        XCTAssertNil(AccountInstanceRecord.sanitizedLabel(String(repeating: "a", count: 49)))
        XCTAssertNil(AccountInstanceRecord.sanitizedLabel("   "))
        XCTAssertNil(AccountInstanceRecord.sanitizedLabel("Team\nOne"))
        XCTAssertNil(AccountInstanceRecord.sanitizedLabel("Team\u{0000}One"))
    }

    /// P8b: root collision resolves symlinks and case-folds for APFS.
    func testRootCollisionResolvesSymlinksAndCaseFoldsForAPFS() throws {
        let dir = try temporaryDirectory()
        let target = dir.appendingPathComponent("RealRoot")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = dir.appendingPathComponent("link-root")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, target.path, "adopted"),
                    ("codex", 3, link.path, "adopted"),
                ])), [])
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, dir.appendingPathComponent("TeamAlpha").path, "adopted"),
                    ("codex", 3, dir.appendingPathComponent("teamalpha").path, "adopted"),
                ])), [])
    }

    /// P8b: only AISM-created roots inside `<appSupport>/account-roots/<id>`
    /// report `isRootRemovable == true`.
    func testIsRootRemovableIsTrueOnlyForAISMManagedContainer() throws {
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let appSupport = URL(fileURLWithPath: "/tmp/aism-support", isDirectory: true)
        let managed = AccountInstanceRecord.managedRootURL(for: claude2, applicationSupport: appSupport)

        let managedRecord = AccountInstanceRecord(
            instance: claude2, label: "Arbeit", rootPath: managed.path, origin: .createdByAISM)
        XCTAssertTrue(managedRecord.isRootRemovable)

        let adoptedRecord = AccountInstanceRecord(
            instance: claude2, label: "Arbeit", rootPath: managed.path, origin: .adopted)
        XCTAssertFalse(adoptedRecord.isRootRemovable)

        let outsideRecord = AccountInstanceRecord(
            instance: claude2, label: "Arbeit", rootPath: "/tmp/other/claude@2", origin: .createdByAISM)
        XCTAssertFalse(outsideRecord.isRootRemovable)

        let dir = try temporaryDirectory()
        let realSupport = dir.appendingPathComponent("AppSupportA", isDirectory: true)
        let otherSupport = dir.appendingPathComponent("AppSupportB", isDirectory: true)
        let realManaged = AccountInstanceRecord.managedRootURL(for: claude2, applicationSupport: realSupport)
        try FileManager.default.createDirectory(at: realManaged, withIntermediateDirectories: true)
        let realManagedRecord = AccountInstanceRecord(
            instance: claude2, label: "Arbeit", rootPath: realManaged.path, origin: .createdByAISM)
        XCTAssertTrue(realManagedRecord.isRootRemovable(in: realSupport))
        XCTAssertFalse(realManagedRecord.isRootRemovable(in: otherSupport))
        XCTAssertFalse(realManagedRecord.isRootRemovable(in: nil))

        let swappedTarget = dir.appendingPathComponent("SwappedTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: swappedTarget, withIntermediateDirectories: true)
        let symlinkManaged = AccountInstanceRecord.managedRootURL(for: claude2, applicationSupport: otherSupport)
        try FileManager.default.createDirectory(
            at: symlinkManaged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkManaged, withDestinationURL: swappedTarget)
        let swappedRecord = AccountInstanceRecord(
            instance: claude2, label: "Arbeit", rootPath: symlinkManaged.path, origin: .createdByAISM)
        XCTAssertFalse(swappedRecord.isRootRemovable(in: otherSupport))

        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, symlinkManaged.path, "adopted")
                ])), [])
    }

    /// Lexical normalization only (review P8a r3, finding C).
    func testRootCollisionIgnoresLexicalPathNoise() {
        XCTAssertEqual(
            decodedInstances(
                registryJSON([
                    ("codex", 2, "/tmp/a//b", "adopted"),
                    ("codex", 3, "/tmp/a/./b/", "adopted"),
                    ("codex", 4, "/tmp/a/b2", "adopted"),
                ])), ["codex@4"])
    }
}
