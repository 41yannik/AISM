import XCTest
import AppKit
import AppCore
import DomainCore
@testable import AppKitUI

/// The chooser lists exactly the offered windows by folder label, and picking
/// an item reports exactly that window's token, nothing else.
@MainActor
final class WindowChooserMenuTests: XCTestCase {

    private let options = [
        WindowChooserOption(
            token: WindowToken(rawValue: "win:a"),
            hostBundleID: "com.microsoft.VSCode", title: "AISM (1) · VS Code"),
        WindowChooserOption(
            token: WindowToken(rawValue: "win:b"),
            hostBundleID: "com.microsoft.VSCode", title: "AISM (2) · VS Code"),
    ]

    func testMenuListsOneEnabledItemPerOptionBelowADisabledHeader() {
        let menu = WindowChooserMenu.make(options: options) { _ in }

        XCTAssertEqual(
            menu.items.map(\.title),
            ["Fenster auswählen", "AISM (1) · VS Code", "AISM (2) · VS Code"])
        XCTAssertFalse(menu.items[0].isEnabled, "the header is not a target")
        XCTAssertTrue(menu.items.dropFirst().allSatisfy(\.isEnabled))
        XCTAssertTrue(menu.items.dropFirst().allSatisfy { $0.target != nil && $0.action != nil })
    }

    func testPickingAnItemReportsOnlyThatToken() throws {
        var picked: [WindowToken] = []
        let menu = WindowChooserMenu.make(options: options) { picked.append($0) }

        let item = try XCTUnwrap(menu.items[2] as? WindowChooserMenu.PickItem)
        _ = (item.target as AnyObject?)?.perform(item.action, with: item)

        XCTAssertEqual(picked, [WindowToken(rawValue: "win:b")])
    }

    func testBuildingTheMenuPicksNothing() {
        var picked: [WindowToken] = []
        _ = WindowChooserMenu.make(options: options) { picked.append($0) }
        XCTAssertTrue(picked.isEmpty, "showing the chooser must never raise a window")
    }
}
