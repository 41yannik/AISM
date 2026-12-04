import AppKit
import SwiftUI
import XCTest
@testable import AppKitUI
import UIModel

/// The diagnostics window's control inventory, following
/// `SettingsControlInventoryTests`: the controls shown must match this list
/// exactly, and each one is performed and its effect checked on a spy (the
/// real pasteboard and save panel would leave the test).
@MainActor
final class DiagnosticsControlInventoryTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func controls<V: View>(_ view: V) -> [String: SettingsControlRecord] {
        let recorder = SettingsControlRecorder()
        let size = NSSize(width: SettingsWindowLayout.width, height: 1_600)
        let host = NSHostingView(
            rootView:
                view
                .environment(\.settingsControlRecorder, recorder)
                .frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return recorder.records
    }

    private let sections = [
        DiagnosticsSection(
            id: "server", title: "Server & Produkt",
            rows: [
                DiagnosticsRow(label: "Events akzeptiert", value: "1")
            ]),
        DiagnosticsSection(
            id: "health", title: "Gesundheit", rows: [],
            emptyNotice: "Noch nicht geprüft."),
    ]

    func testDiagnosticsControlsAllAct() {
        var calls: [String] = []
        let records = controls(
            DiagnosticsSectionsView(
                sections: sections,
                onRefresh: { calls.append("refresh") },
                onCopy: { calls.append("copy") },
                onSave: { calls.append("save") }))

        XCTAssertEqual(
            Set(records.keys),
            ["diagnostics.refresh", "diagnostics.copy", "diagnostics.save"],
            "every diagnostics control has an inventory entry")
        XCTAssertEqual(records["diagnostics.copy"]?.title, "Kopieren")
        XCTAssertEqual(records["diagnostics.save"]?.title, "Sichern …")
        guard case .presents(let what)? = records["diagnostics.save"]?.kind else {
            return XCTFail("Sichern … must present the save panel")
        }
        XCTAssertFalse(what.isEmpty)

        for id in ["diagnostics.refresh", "diagnostics.copy", "diagnostics.save"] {
            records[id]?.perform()
        }
        XCTAssertEqual(calls, ["refresh", "copy", "save"])
    }

    /// The window uses only recorded controls, so this inventory sees every one.
    func testDiagnosticsViewUsesOnlyRecordedControls() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AppKitUI/DiagnosticsView.swift")
        let raw = try NSRegularExpression(pattern: #"(?<![A-Za-z])(Button|Toggle|Picker|Link)\s*[\(\{]"#)
        let violations = try String(contentsOf: source, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .filter { raw.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        XCTAssertTrue(violations.isEmpty, violations.joined(separator: "\n"))
    }
}
