import XCTest
import DomainCore
@testable import UIModel

/// Settings acceptance: every settings control that stores a value has a
/// working setter/getter round-trip through `SettingsStore` with a defined
/// default on a fresh device, every preference key literal in `SettingsStore`
/// is accounted for, and every stored value survives a relaunch through the
/// preferences-file path (never cfprefsd). A new toggle or picker in the
/// catalog, a new key in the store, or a changed default fails these tests
/// until the tables below are updated on purpose.
final class SettingsControlPersistenceTests: XCTestCase {

    final class MemoryKeyValueStore: KeyValueStore {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        func string(forKey key: String) -> String? { strings[key] }
        func setString(_ value: String?, forKey key: String) { strings[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
        /// An absent key reads `.unrecorded`, as the production stores report
        /// it; the protocol default would fold it into `.recorded(false)`.
        func storedFlag(forKey key: String) -> StoredFlag {
            bools[key].map(StoredFlag.recorded) ?? .unrecorded
        }
    }

    /// One persisted value a settings control can change. Reads and writes
    /// are normalized to strings so every case compares the same way; the
    /// stored key is pinned beside it so a rename (a format change, rule 5)
    /// fails here.
    private enum Stored: Equatable {
        case hotkeySpec
        case hotkeyDisabled
        case hidesUsageButton
        case signalPresentation
        case usageAccountMode(String)

        var key: String {
            switch self {
            case .hotkeySpec: return "de.yannik.AISessionMonitor.hotkeySpec"
            case .hotkeyDisabled: return "de.yannik.AISessionMonitor.hotkeyDisabled"
            case .hidesUsageButton: return "de.yannik.AISessionMonitor.hidesUsageButton"
            case .signalPresentation: return "de.yannik.AISessionMonitor.signalPresentation"
            case .usageAccountMode(let provider):
                return "de.yannik.AISessionMonitor.usageAccountMode." + provider
            }
        }

        var isBooleanBacked: Bool {
            switch self {
            case .hotkeyDisabled, .hidesUsageButton: return true
            case .hotkeySpec, .signalPresentation, .usageAccountMode: return false
            }
        }

        /// What a store over an untouched backing reads. `hotkeySpec` is
        /// nil ("use the default toggle"); every other key reads its
        /// documented default without the key being present.
        var freshDeviceRead: String? {
            switch self {
            case .hotkeySpec: return nil
            case .hotkeyDisabled, .hidesUsageButton: return "false"
            case .signalPresentation: return "dot"
            case .usageAccountMode: return "auto"
            }
        }

        /// The values a user can pick, in an order that leaves the default
        /// reachable at both ends.
        var alternativeValues: [String] {
            switch self {
            case .hotkeySpec: return ["cmd+shift+k", "ctrl+alt+p"]
            case .hotkeyDisabled, .hidesUsageButton: return ["true", "false"]
            case .signalPresentation: return ["symbol", "dot"]
            case .usageAccountMode: return ["api", "subscription", "auto"]
            }
        }

        func read(_ store: SettingsStore) -> String? {
            switch self {
            case .hotkeySpec: return store.hotkeySpec
            case .hotkeyDisabled: return store.hotkeyDisabled ? "true" : "false"
            case .hidesUsageButton: return store.hidesUsageButton ? "true" : "false"
            case .signalPresentation: return store.signalPresentation.rawValue
            case .usageAccountMode(let provider):
                return store.usageAccountMode(for: provider).rawValue
            }
        }

        func write(_ value: String, to store: SettingsStore) {
            switch self {
            case .hotkeySpec: store.hotkeySpec = value
            case .hotkeyDisabled: store.hotkeyDisabled = value == "true"
            case .hidesUsageButton: store.hidesUsageButton = value == "true"
            case .signalPresentation:
                store.signalPresentation = SignalPresentation(rawValue: value) ?? .dot
            case .usageAccountMode(let provider):
                store.setUsageAccountMode(
                    UsageAccountMode(rawValue: value) ?? .auto,
                    for: provider)
            }
        }

        func assertRawValue(
            _ value: String, in memory: MemoryKeyValueStore,
            control id: String, file: StaticString = #filePath,
            line: UInt = #line
        ) {
            if isBooleanBacked {
                XCTAssertEqual(
                    memory.bools[key] ?? false, value == "true",
                    "\(id): raw value of \(key)", file: file, line: line)
            } else {
                XCTAssertEqual(
                    memory.strings[key], value,
                    "\(id): raw value of \(key)", file: file, line: line)
            }
        }
    }

    /// How a settings-surface control gets its persisted value, if at all.
    private enum Backing: Equatable {
        case stored(Stored)
        /// Login-start is `SMAppService.mainApp.status`, its single source
        /// of truth (see the `SettingsStore` doc comment); no preference key.
        case loginItemSystem
    }

    /// Exactly which settings controls persist a value, and in which key.
    /// The set is asserted against `ControlCatalog.settings` below, so a new
    /// toggle or picker fails until its backing is decided here.
    private static let backedControls: [String: Backing] = [
        "general.startAtLogin": .loginItemSystem,
        "general.usageButton": .stored(.hidesUsageButton),
        "general.signalPresentation": .stored(.signalPresentation),
        "general.hoverUsage.claude-code": .stored(.usageAccountMode("claude-code")),
        "general.hoverUsage.codex": .stored(.usageAccountMode("codex")),
        // The two hotkey actions write preferences too: the recorder stores
        // the captured spec, "Entfernen" stores the disabled flag.
        "general.recordShortcut": .stored(.hotkeySpec),
        "general.removeShortcut": .stored(.hotkeyDisabled),
    ]

    /// Every literal preference key in `Sources/UIModel/SettingsStore.swift`.
    private static let pinnedKeyLiterals: [String] = [
        "de.yannik.AISessionMonitor.hotkeySpec",
        "de.yannik.AISessionMonitor.hotkeyDisabled",
        "de.yannik.AISessionMonitor.hidesUsageButton",
        "de.yannik.AISessionMonitor.onboardingCompleted",
        "de.yannik.AISessionMonitor.onboardingStep",
        "de.yannik.AISessionMonitor.providerSetupOptedOut",
        "de.yannik.AISessionMonitor.providerSetupReofferDeclined",
        "de.yannik.AISessionMonitor.signalPresentation",
        "de.yannik.AISessionMonitor.usageAccountMode.",
        "de.yannik.AISessionMonitor.accountInstances",
    ]

    private var settingsStoreSource: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/UIModel/SettingsStore.swift")
    }

    // MARK: Catalog coverage

    /// Every settings toggle and picker, expanded over its dynamic suffixes,
    /// is classified exactly once; the classification contains no control the
    /// catalog does not render. A new value control without a backing entry,
    /// or a removed control still listed here, fails.
    func testEverySettingsToggleAndPickerHasABackingEntryExactlyOnce() {
        var valueControls: Set<String> = []
        for entry in ControlCatalog.settings
        where entry.kind == .toggle || entry.kind == .picker {
            valueControls.formUnion(ControlCatalog.expand(entry))
        }
        // The two hotkey actions persist as well; they are actions in the
        // catalog and pinned here so a removal is noticed too.
        let persistedActions: Set<String> = ["general.recordShortcut", "general.removeShortcut"]
        for id in persistedActions {
            XCTAssertEqual(ControlCatalog.entry(for: id, surface: .settings)?.kind, .action, id)
        }
        let expected = valueControls.union(persistedActions)
        XCTAssertEqual(Set(Self.backedControls.keys), expected)
        for id in expected {
            XCTAssertTrue(ControlCatalog.contains(id, surface: .settings), id)
        }
    }

    /// The dynamic hover-usage family in the catalog and the classification
    /// table list the same providers, so a new usage-capable provider needs
    /// its own entry.
    func testTheHoverUsageEntriesFollowTheCatalogSuffixes() {
        let suffixes = ControlCatalog.suffixes(for: .usageCapableProviders) ?? []
        XCTAssertEqual(suffixes, ["claude-code", "codex"])
        let classified = Self.backedControls.compactMap { _, backing -> String? in
            guard case .stored(.usageAccountMode(let provider)) = backing else { return nil }
            return provider
        }
        XCTAssertEqual(classified.sorted(), suffixes.sorted())
    }

    // MARK: Round-trip and defaults per control

    /// For every stored control: a fresh store reads the pinned default
    /// without writing anything, and every selectable value survives a
    /// write, a read, and a new store instance over the same backing (a
    /// restart at store level), landing under its pinned key.
    func testEveryStoredControlHasAFreshDefaultAndARoundTrip() {
        for (id, backing) in Self.backedControls {
            guard case .stored(let stored) = backing else { continue }

            let untouched = MemoryKeyValueStore()
            let fresh = SettingsStore(backing: untouched)
            XCTAssertEqual(
                stored.read(fresh), stored.freshDeviceRead,
                "\(id): default on a fresh store")
            XCTAssertTrue(
                untouched.strings.isEmpty && untouched.bools.isEmpty,
                "\(id): reading a fresh store must write nothing")

            for value in stored.alternativeValues {
                let memory = MemoryKeyValueStore()
                stored.write(value, to: SettingsStore(backing: memory))
                stored.assertRawValue(value, in: memory, control: id)
                let restarted = SettingsStore(backing: memory)
                XCTAssertEqual(
                    stored.read(restarted), value,
                    "\(id): \(value) survives a new store instance")
            }
        }
    }

    // MARK: Every persisted key has a default

    /// The literal scan and the pinned list must agree, and the pinned
    /// literals must still be the store's own constants: a renamed or new
    /// key fails here until its default is added on purpose.
    func testEveryPreferenceKeyLiteralInTheStoreIsPinned() throws {
        let source = try String(contentsOf: settingsStoreSource, encoding: .utf8)
        let pattern = try NSRegularExpression(
            pattern: #""(de\.yannik\.AISessionMonitor\.[^"]*)""#)
        let range = NSRange(source.startIndex..., in: source)
        let found = Set(
            pattern.matches(in: source, range: range).compactMap { match -> String? in
                guard let matchRange = Range(match.range(at: 1), in: source) else { return nil }
                return String(source[matchRange])
            })
        XCTAssertEqual(
            found, Set(Self.pinnedKeyLiterals),
            "preference key literals in SettingsStore.swift changed")
    }

    func testThePinnedLiteralsAreTheStoreSCurrentConstants() {
        XCTAssertEqual(
            SettingsStore.hotkeySpecKey,
            "de.yannik.AISessionMonitor.hotkeySpec")
        XCTAssertEqual(
            SettingsStore.hotkeyDisabledKey,
            "de.yannik.AISessionMonitor.hotkeyDisabled")
        XCTAssertEqual(
            SettingsStore.hidesUsageButtonKey,
            "de.yannik.AISessionMonitor.hidesUsageButton")
        XCTAssertEqual(
            SettingsStore.onboardingCompletedKey,
            "de.yannik.AISessionMonitor.onboardingCompleted")
        XCTAssertEqual(
            SettingsStore.onboardingStepKey,
            "de.yannik.AISessionMonitor.onboardingStep")
        XCTAssertEqual(
            SettingsStore.providerSetupOptedOutKey,
            "de.yannik.AISessionMonitor.providerSetupOptedOut")
        XCTAssertEqual(
            SettingsStore.providerSetupReofferDeclinedKey,
            "de.yannik.AISessionMonitor.providerSetupReofferDeclined")
        XCTAssertEqual(
            SettingsStore.signalPresentationKey,
            "de.yannik.AISessionMonitor.signalPresentation")
        XCTAssertEqual(
            SettingsStore.accountInstancesKey,
            "de.yannik.AISessionMonitor.accountInstances")
        XCTAssertEqual(
            SettingsStore.usageAccountModeKey("claude-code"),
            "de.yannik.AISessionMonitor.usageAccountMode.claude-code")
    }

    /// A fresh device (no preferences file, no keys recorded) starts in a
    /// consistent state: every read has a defined default, nothing reads as
    /// an error, and the provider-setup evidence stays `.unrecorded` rather
    /// than fail-closed.
    func testAFreshStoreReadsADefinedDefaultForEveryKey() {
        assertFreshDeviceDefaults(SettingsStore(backing: MemoryKeyValueStore()))
    }

    private func assertFreshDeviceDefaults(
        _ store: SettingsStore, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertNil(store.hotkeySpec, file: file, line: line)
        XCTAssertFalse(store.hotkeyDisabled, file: file, line: line)
        XCTAssertFalse(store.hidesUsageButton, file: file, line: line)
        XCTAssertFalse(store.onboardingCompleted, file: file, line: line)
        XCTAssertEqual(store.onboardingSetupStep, .welcome, file: file, line: line)
        XCTAssertEqual(store.providerSetupOptOutEvidence, .unrecorded, file: file, line: line)
        XCTAssertFalse(store.providerSetupOptedOut, file: file, line: line)
        XCTAssertFalse(store.providerSetupReofferDeclined, file: file, line: line)
        XCTAssertEqual(store.signalPresentation, .dot, file: file, line: line)
        XCTAssertEqual(store.accountInstances, .empty, file: file, line: line)
        for providerID in ControlCatalog.suffixes(for: .usageCapableProviders) ?? [] {
            XCTAssertEqual(
                store.usageAccountMode(for: providerID), .auto,
                providerID, file: file, line: line)
        }
        XCTAssertEqual(
            store.usageAccountMode(for: "unknown-provider"), .auto,
            file: file, line: line)
        XCTAssertEqual(store.effectiveHotkey(), .defaultToggle, file: file, line: line)
    }

    // MARK: Relaunch through the preferences file

    /// The product's own relaunch path: a preferences file re-opened by a
    /// new store instance. A fresh file reads every default and stays
    /// absent while only read; the values a user changed, and the standing
    /// provider-setup decision, come back unchanged after the relaunch.
    func testEveryStoredControlSurvivesARelaunchThroughThePreferencesFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-settings-relaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = url.appendingPathComponent("prefs.plist")

        func open() -> SettingsStore {
            SettingsStore.persisted(
                requestedSuite: nil,
                legacySuite: nil,
                requestedFile: file,
                ownBundleIdentifier: PreferenceDomains.appBundle,
                defaults: { name in
                    XCTFail("no suite may be opened: \(name)")
                    return nil
                }
            ).store
        }

        let fresh = open()
        assertFreshDeviceDefaults(fresh)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: file.path),
            "reading a fresh device creates no preferences file")

        for (_, backing) in Self.backedControls {
            guard case .stored(let stored) = backing,
                let value = stored.alternativeValues.first
            else { continue }
            stored.write(value, to: fresh)
        }
        try fresh.recordProviderSetupOptOut()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: file.path),
            "changing a value records into the preferences file")

        let relaunch = open()
        for (id, backing) in Self.backedControls {
            guard case .stored(let stored) = backing,
                let value = stored.alternativeValues.first
            else { continue }
            XCTAssertEqual(
                stored.read(relaunch), value,
                "\(id): \(value) survives the relaunch")
        }
        XCTAssertTrue(
            relaunch.providerSetupOptedOut,
            "the standing uninstall decision survives the relaunch")
        // Keys the user never touched keep their defaults after the relaunch.
        XCTAssertFalse(relaunch.onboardingCompleted)
        XCTAssertEqual(relaunch.onboardingSetupStep, .welcome)
        XCTAssertFalse(relaunch.providerSetupReofferDeclined)
    }
}
