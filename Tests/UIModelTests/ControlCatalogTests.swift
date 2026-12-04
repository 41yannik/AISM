import XCTest
import DomainCore
@testable import UIModel

/// The catalog of every user control: one entry per id or id family, every
/// family expands to real ids, every id names its surface. The inventory
/// tests in AppKitUITests check the rendered controls against this list.
final class ControlCatalogTests: XCTestCase {

    func testNoIdOrPrefixIsListedTwice() {
        var seen: Set<String> = []
        var duplicates: [String] = []
        for entry in ControlCatalog.all {
            if !seen.insert(entry.id).inserted { duplicates.append(entry.id) }
        }
        XCTAssertEqual(duplicates, [])
    }

    func testEveryIdIsNamespacedByItsSurfaceAndWellFormed() {
        let namespaces: [ControlSurface: Set<String>] = [
            .settings: ["general", "providers", "detail", "permissions", "privacy", "about"],
            .onboarding: ["onboarding"],
            .panel: ["panel"],
            .board: ["board"],
            .usage: ["usage"],
            .diagnostics: ["diagnostics"],
        ]
        for entry in ControlCatalog.all {
            let parts = entry.id.split(separator: ".", omittingEmptySubsequences: false)
            XCTAssertGreaterThanOrEqual(parts.count, 2, entry.id)
            XCTAssertTrue(
                namespaces[entry.surface]?.contains(String(parts[0])) ?? false,
                "\(entry.id) is not in a \(entry.surface) namespace")
            if entry.isDynamic {
                XCTAssertTrue(entry.id.hasSuffix("."), "dynamic prefix \(entry.id) must end with a dot")
            } else {
                XCTAssertFalse(entry.id.hasSuffix("."), entry.id)
                XCTAssertFalse(entry.id.contains(".."), entry.id)
            }
        }
    }

    func testEveryCatalogBackedPrefixExpandsToAtLeastOneId() {
        for entry in ControlCatalog.all where entry.isDynamic {
            guard let source = entry.dynamic, source != .sessions else { continue }
            if source == .unsupportedAccounts, UsageAccountCatalog.unsupported.isEmpty { continue }
            let expanded = ControlCatalog.expand(entry)
            XCTAssertFalse(expanded.isEmpty, "\(entry.id) expands to nothing")
            for id in expanded {
                XCTAssertTrue(entry.matches(id), "\(entry.id) does not match its own expansion \(id)")
                XCTAssertTrue(ControlCatalog.contains(id, surface: entry.surface))
            }
        }
    }

    func testSessionPrefixesAreTheOnlyRuntimeFamilies() {
        let runtime = ControlCatalog.all.filter { $0.dynamic == .sessions }.map(\.id)
        XCTAssertEqual(
            Set(runtime),
            [
                "panel.session.", "panel.markSeen.",
                "board.row.", "board.open.", "board.markSeen.",
            ])
        for entry in ControlCatalog.all where entry.dynamic == .sessions {
            XCTAssertEqual(ControlCatalog.expand(entry), [entry.id], "runtime data has no expansion")
            XCTAssertTrue(ControlCatalog.contains(entry.id + "claude-code:s1", surface: entry.surface))
            XCTAssertFalse(
                ControlCatalog.contains(entry.id, surface: entry.surface),
                "a bare prefix is not a control")
        }
    }

    /// Browser-first sign-in (ADR-021 amendment 2026-10-24): every catalog
    /// account's row carries `providers.signIn.<id>`, whatever its route, and
    /// the old "Verbinden" family is gone.
    func testEveryAccountHasARowSignInControl() {
        for id in UsageAccountCatalog.all.map(\.id) {
            XCTAssertTrue(ControlCatalog.contains("providers.signIn." + id, surface: .settings), id)
            XCTAssertTrue(ControlCatalog.contains("providers.cancelSignIn." + id, surface: .settings), id)
            XCTAssertTrue(ControlCatalog.contains("providers.authorize." + id, surface: .settings), id)
            XCTAssertFalse(ControlCatalog.contains("providers.connect." + id, surface: .settings), id)
        }
        XCTAssertTrue(ControlCatalog.contains("detail.keyPageSignIn", surface: .settings))
        XCTAssertEqual(ControlCatalog.suffixes(for: .accounts), UsageAccountCatalog.all.map(\.id))
        XCTAssertEqual(ControlCatalog.suffixes(for: .usageCapableProviders), ["claude-code", "codex"])
    }

    func testEverySurfaceHasControlsAndLookupIsPerSurface() {
        for surface in ControlSurface.allCases {
            XCTAssertFalse(ControlCatalog.all.filter { $0.surface == surface }.isEmpty, "\(surface)")
        }
        XCTAssertTrue(ControlCatalog.contains("panel.close", surface: .panel))
        XCTAssertFalse(ControlCatalog.contains("panel.close", surface: .board))
        XCTAssertFalse(ControlCatalog.contains("panel.nothing", surface: .panel))
        XCTAssertEqual(
            ControlCatalog.entry(for: "providers.signIn.codex", surface: .settings)?.kind,
            .action)
        XCTAssertEqual(
            ControlCatalog.entry(for: "providers.signIn.kimi", surface: .settings)?.kind,
            .action)
    }

    /// The two-method sheet (P7): every control of both sections is listed,
    /// and the ones that ask first are presenting.
    func testTheTwoMethodSheetControlsAreListed() {
        for id in [
            "detail.signIn", "detail.consoleSignIn", "detail.terminalSignIn",
            "detail.copyTerminalCommand",
            "detail.cancelSignIn", "detail.saveKey", "detail.replaceKey",
            "detail.cancelReplaceKey", "detail.authorizeKey",
        ] {
            XCTAssertEqual(ControlCatalog.entry(for: id, surface: .settings)?.kind, .action, id)
        }
        for id in ["detail.signOut", "detail.removeKey", "detail.handKeyToClient"] {
            XCTAssertEqual(ControlCatalog.entry(for: id, surface: .settings)?.kind, .presents, id)
        }
        XCTAssertEqual(ControlCatalog.entry(for: "detail.keyPage", surface: .settings)?.kind, .link)
    }

    // MARK: Account instances (plan P8a)

    /// The suffix sources list instance 1 only, byte for byte as before; a
    /// further instance's control still matches its family by prefix.
    func testAccountInstanceControlsMatchTheirFamilyWithoutChangingTheSuffixLists() {
        XCTAssertEqual(ControlCatalog.suffixes(for: .accounts), UsageAccountCatalog.all.map(\.id))
        XCTAssertFalse((ControlCatalog.suffixes(for: .accounts) ?? []).contains { $0.contains("@") })
        let second = AccountInstanceID(provider: "claude", number: 2)!.rawValue
        XCTAssertTrue(ControlCatalog.contains("providers.details." + second, surface: .settings))
        XCTAssertTrue(ControlCatalog.contains("providers.signIn." + second, surface: .settings))
        XCTAssertTrue(ControlCatalog.contains("providers.details.claude", surface: .settings))
        XCTAssertFalse(ControlCatalog.contains("providers.details.", surface: .settings))
    }
}
