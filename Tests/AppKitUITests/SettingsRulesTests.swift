import XCTest
@testable import AppCore
@testable import AppKitUI
import UIModel

/// Operator rules of 2026-10-01, checked against the source so they cannot
/// quietly erode:
///
/// 1. Every surface uses only the recorded controls (`SettingsButton`,
///    `SettingsToggle`, `SettingsPicker`, `SettingsLink`, `PanelButton`,
///    `PanelIconButton`, `.recordedGesture`), so the control inventory tests
///    see and perform every control. Buttons of a confirmation dialog
///    (`.alert`) are the one exception.
/// 2. No repair or diagnose tool is offered to a user: AISM repairs itself.
/// 3. The settings have no diagnose page and always open on Allgemein.
final class SettingsRulesTests: XCTestCase {
    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    private func text(of relativePath: String) throws -> String {
        try String(contentsOf: sources.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func lines(of relativePath: String) throws -> [String] {
        try text(of: relativePath).components(separatedBy: .newlines)
    }

    private func isComment(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    private func appKitUIFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: sources.appendingPathComponent("AppKitUI").path)
            .filter { $0.hasSuffix(".swift") }.sorted()
    }

    // MARK: Rule 1: recorded controls only

    /// Files that may contain a plain control, each with the reason.
    private static let plainControlAllowlist: [String: String] = [
        "SettingsControls.swift": "the recorded settings wrappers themselves",
        "ControlRecording.swift": "the recorded panel wrappers themselves",
        "SignalButton.swift": "SignalButton's inner Button: the signal dot, wrapped by PanelButton",
    ]

    func testEveryViewUsesOnlyRecordedControls() throws {
        var violations: [String] = []
        for file in try appKitUIFiles() where Self.plainControlAllowlist[file] == nil {
            for line in PlainControlScan.violations(in: try text(of: "AppKitUI/\(file)")) {
                violations.append("\(file):\(line.number): \(line.text)")
            }
        }
        XCTAssertTrue(
            violations.isEmpty,
            "plain controls bypass the inventory tests:\n" + violations.joined(separator: "\n"))
    }

    /// Gestures are controls too: every `.onTapGesture`, `.contextMenu` and
    /// `.gesture(` in the UI source must sit in a modifier chain that also
    /// carries a `.recordedGesture(`, or the inventory never sees them.
    func testEveryTapGestureAndContextMenuIsRecorded() throws {
        var violations: [String] = []
        for file in try appKitUIFiles() where file != "ControlRecording.swift" {
            for line in GestureScan.violations(in: try text(of: "AppKitUI/\(file)")) {
                violations.append("\(file):\(line.number): \(line.text)")
            }
        }
        XCTAssertTrue(
            violations.isEmpty,
            "gestures without a recordedGesture:\n" + violations.joined(separator: "\n"))
    }

    /// The guard fires: the board row without its `.recordedGesture` lines is
    /// reported at the tap gesture and at the context menu; a chain that keeps
    /// them is not. The rule is per modifier chain, not per file.
    func testGestureScanFlagsAChainWithoutRecordedGesture() throws {
        let original = try text(of: "AppKitUI/SessionBoardView.swift")
        XCTAssertEqual(GestureScan.violations(in: original), [], "today's board records both gestures")
        let stripped = original.components(separatedBy: .newlines)
            .filter {
                !$0.contains(".recordedGesture(") && !$0.contains("isEnabled: row.canNavigate, perform: open)")
                    && !$0.contains("present: row.canAcknowledge, perform: markSeen)")
            }
            .joined(separator: "\n")
        XCTAssertEqual(
            GestureScan.violations(in: stripped).map(\.text),
            [".onTapGesture(perform: open)", ".contextMenu {"])

        XCTAssertEqual(
            GestureScan.violations(
                in: """
                    HStack { Text("a") }
                        .padding(4)
                        .contextMenu {
                            PanelButton("x", id: "board.markSeen.a") {}
                        }
                        .onTapGesture { open() }
                        .recordedGesture(id: "board.row.a", title: "x", perform: open)
                    Text("b")
                        .onTapGesture { other() }
                    """
            ).map(\.number), [9], "the second chain has no recordedGesture of its own")
    }

    func testGestureScanFlagsGestureWithoutRecordedGesture() {
        XCTAssertEqual(
            GestureScan.violations(
                in: """
                    Text("a")
                        .gesture(DragGesture())
                    Text("b")
                        .gesture(DragGesture())
                        .recordedGesture(id: "board.pan", title: "x", perform: {})
                    """
            ).map(\.number), [2], "the first .gesture chain has no recordedGesture")
    }

    /// The allowlist names only files that exist and still need it.
    func testPlainControlAllowlistIsCurrent() throws {
        let files = Set(try appKitUIFiles())
        for (file, reason) in Self.plainControlAllowlist {
            XCTAssertTrue(files.contains(file), "\(file) is allowlisted but gone")
            XCTAssertFalse(reason.isEmpty)
            XCTAssertFalse(
                PlainControlScan.violations(in: try text(of: "AppKitUI/\(file)")).isEmpty,
                "\(file) no longer needs its allowlist entry")
        }
    }

    /// The guard fires: a panel view with one plain Button is reported with
    /// its line, while the recorded wrappers and comments are not.
    func testScanFlagsAPlainButtonInAPanelFile() throws {
        var mutated = try lines(of: "AppKitUI/PanelHeaderView.swift")
        let marker = mutated.firstIndex { $0.contains("settingsButton") && !$0.contains("private") }
        let index = try XCTUnwrap(marker)
        mutated.insert("                Button(action: onClose) { Text(\"x\") }", at: index + 1)
        let violations = PlainControlScan.violations(in: mutated.joined(separator: "\n"))
        XCTAssertEqual(violations.map(\.number), [index + 2])
        XCTAssertEqual(violations.first?.text, "Button(action: onClose) { Text(\"x\") }")

        XCTAssertEqual(
            PlainControlScan.violations(
                in: """
                    PanelButton("x", id: "panel.x") {}
                    PanelIconButton(systemImage: "gear", title: "x", id: "panel.y") {}
                    SettingsToggle("x", id: "general.x", isOn: $on)
                    // Button("in a comment") {}
                    .buttonStyle(.plain)
                    .recordedGesture(id: "board.row.a", title: "x") {}
                    """
            ).map(\.number), [])
    }

    /// Only `.alert` is exempt. A plain Button inside `.sheet`, `.popover`,
    /// `.confirmationDialog` or `.contextMenu` is a control of ours and must
    /// use a recorded wrapper, so it is flagged like any other.
    func testScanFlagsPlainButtonsInsideSheetsAndOtherPresentations() {
        let sample = """
            .sheet(isPresented: $shown) {
                VStack {
                    Button("Fertig") { shown = false }
                    SettingsButton("Fertig", id: "detail.done") { shown = false }
                }
            }
            .popover(isPresented: $pop) { Button("x") {} }
            .confirmationDialog("Löschen?", isPresented: $confirm) {
                Button("Löschen", role: .destructive) { delete() }
            }
            .contextMenu { Button("Als gesehen markieren") {} }
            .alert("Löschen?", isPresented: $alert) { Button("OK") {} }
            """
        XCTAssertEqual(PlainControlScan.violations(in: sample).map(\.number), [3, 7, 9, 11])
    }

    /// Alert buttons are exempt whether or not the alert has a `message:`
    /// closure; the first plain control after the alert is reported again.
    func testScanTracksAlertBracesWithAndWithoutMessage() {
        let withoutMessage = """
            .alert("Löschen?", isPresented: $confirm) {
                Button("Abbrechen", role: .cancel) {}
                Button("Löschen", role: .destructive) { delete() }
            }
            Button("Plain") {}
            """
        XCTAssertEqual(PlainControlScan.violations(in: withoutMessage).map(\.number), [5])

        let withMessage = """
            .alert("Löschen?", isPresented: $confirm) {
                Button("Abbrechen", role: .cancel) {}
                Button("Löschen", role: .destructive) {
                    delete()
                }
            } message: {
                Text("Weg ist weg.")
            }
            Button("Plain") {}
            Toggle("Plain", isOn: $on)
            """
        XCTAssertEqual(PlainControlScan.violations(in: withMessage).map(\.number), [9, 10])

        let nested = """
            .alert("A", isPresented: $a) { Button("x") {} }
            .alert("B", isPresented: $b) {
                Button("y") {}
            } message: { Text("m") }
            Picker("Plain", selection: $s) {}
            """
        XCTAssertEqual(PlainControlScan.violations(in: nested).map(\.number), [5])
    }

    // MARK: ControlCatalog

    /// Every id literal in the UI source is in the catalog for its surface,
    /// so the catalog cannot lag behind a view; dynamic ids are matched by
    /// their prefix.
    func testEveryControlIdInTheSourceIsCatalogued() throws {
        let literal = try NSRegularExpression(pattern: #"id: "([a-zA-Z.]+(?:\\\([^)]*\))?)""#)
        let namespaces: [String: ControlSurface] = [
            "general": .settings, "providers": .settings, "detail": .settings,
            "permissions": .settings, "privacy": .settings, "about": .settings,
            "onboarding": .onboarding, "panel": .panel, "board": .board, "usage": .usage,
            "diagnostics": .diagnostics,
        ]
        var seen = 0
        var problems: [String] = []
        for file in try appKitUIFiles() {
            for (index, line) in try lines(of: "AppKitUI/\(file)").enumerated() where !isComment(line) {
                let range = NSRange(line.startIndex..., in: line)
                for match in literal.matches(in: line, range: range) {
                    guard let idRange = Range(match.range(at: 1), in: line) else { continue }
                    let id = String(line[idRange])
                    // Other identified values (screens, rows) have no dot.
                    guard id.contains(".") else { continue }
                    seen += 1
                    // A dynamic id like `providers.signIn.\(account.id)` is
                    // checked as its prefix plus a synthetic suffix: the
                    // catalog matches dynamic entries by prefix, so any
                    // non-empty suffix stands for the real account or session.
                    let probe = id.contains("\\(") ? String(id.prefix { $0 != "\\" }) + "probe" : id
                    let namespace = String(probe.prefix { $0 != "." })
                    guard let surface = namespaces[namespace] else {
                        problems.append("\(file):\(index + 1) \(id) has no known namespace")
                        continue
                    }
                    if !ControlCatalog.contains(probe, surface: surface) {
                        problems.append("\(file):\(index + 1) \(id) is not in ControlCatalog.\(surface.rawValue)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(seen, 50, "the id scan found too few controls to be trusted")
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "\n"))
    }

    /// The header ids are built from a namespace variable, which the literal
    /// scan above cannot see; pin them here.
    func testPanelHeaderIdsAreCatalogued() {
        for action in ["usage", "expand", "collapse", "settings", "close"] {
            if action != "collapse" {
                XCTAssertTrue(ControlCatalog.contains("panel.\(action)", surface: .panel), action)
            }
            if action != "usage" && action != "expand" {
                XCTAssertTrue(ControlCatalog.contains("board.\(action)", surface: .board), action)
            }
        }
    }

    @MainActor
    func testCatalogUsageProvidersMatchTheSettingsModel() {
        XCTAssertEqual(
            ControlCatalog.usageCapableProviderIDs,
            SettingsModel.usageCapableProviders.map(\.id))
    }

    // MARK: Rule 2 and 3

    /// No string a user can read offers a repair. The support-only
    /// diagnostics report (hidden behind Option in the menu) is excluded.
    func testNoUserFacingTextOffersARepair() throws {
        let literal = try NSRegularExpression(pattern: #""[^"\n]*(eparier|Diagnose\b)[^"\n]*""#)
        let excluded: Set<String> = [
            "DiagnosticsView.swift", "DiagnosticsWindowController.swift",
            "StatusItemController.swift",
        ]
        var violations: [String] = []
        for directory in ["AppKitUI", "UIModel"] {
            let folder = sources.appendingPathComponent(directory)
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path)
            where file.hasSuffix(".swift") && !excluded.contains(file) {
                for (index, line) in try lines(of: "\(directory)/\(file)").enumerated()
                where !isComment(line) && !line.contains("///") {
                    let range = NSRange(line.startIndex..., in: line)
                    if literal.firstMatch(in: line, range: range) != nil {
                        violations.append("\(directory)/\(file):\(index + 1)")
                    }
                }
            }
        }
        XCTAssertTrue(
            violations.isEmpty,
            "repair or diagnose text shown to users:\n"
                + violations.joined(separator: "\n"))
    }

    func testPanelStatesOfferNoDiagnoseOrRepairAction() {
        for kind in EmptyStateKind.all {
            XCTAssertNotEqual(kind.actionTitle, "Diagnose", "\(kind)")
            XCTAssertNotEqual(kind.actionTitle, "Reparieren", "\(kind)")
        }
    }

    func testSettingsHaveNoDiagnosePage() {
        XCTAssertEqual(
            SettingsPane.allCases,
            [.general, .providers, .permissions, .privacy, .about])
        XCTAssertFalse(SettingsPane.allCases.map(\.title).contains("Diagnose"))
    }
}

/// Finds plain `Button`, `Toggle`, `Picker` and `Link` uses outside `.alert`
/// closures. A view file is one string; the result names each offending line.
///
/// `.alert` is the only exemption: its buttons are the system dialog's own
/// and cannot be wrapped. `.sheet`, `.popover`, `.confirmationDialog` and
/// `.contextMenu` show our views, so a plain control inside them is flagged
/// and must become a recorded wrapper.
enum PlainControlScan {
    struct Violation: Equatable {
        let number: Int
        let text: String
    }

    private static let plainControl = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(Button|Toggle|Picker|Link)\s*[\(\{]"#)

    static func violations(in source: String) -> [Violation] {
        let lines = source.components(separatedBy: .newlines)
        let exempt = alertLines(lines)
        var found: [Violation] = []
        for (index, line) in lines.enumerated() where !exempt.contains(index) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            let range = NSRange(line.startIndex..., in: line)
            if plainControl.firstMatch(in: line, range: range) != nil {
                found.append(Violation(number: index + 1, text: trimmed))
            }
        }
        return found
    }

    /// Line indexes inside an `.alert(...) { ... }` call, including a
    /// trailing `message: { ... }` closure. Tracks parentheses and braces
    /// from `.alert(` on; when the depth returns to zero the call is over
    /// unless a trailing closure (`{` or `label: {`) follows.
    static func alertLines(_ lines: [String]) -> Set<Int> {
        var exempt: Set<Int> = []
        var inAlert = false
        var depth = 0

        func trailerFollows(line: Int, column: Int) -> Bool {
            var l = line
            var c = column
            while l < lines.count {
                let rest = String(lines[l].dropFirst(c)).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty { l += 1; c = 0; continue }
                if rest.hasPrefix("{") { return true }
                let label = rest.prefix { $0.isLetter }
                let afterLabel = rest.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
                return !label.isEmpty && afterLabel.hasPrefix(":")
                    && afterLabel.dropFirst().trimmingCharacters(in: .whitespaces).hasPrefix("{")
            }
            return false
        }

        for (index, line) in lines.enumerated() {
            let characters = Array(line)
            var column = 0
            while column < characters.count {
                if !inAlert {
                    let rest = String(characters[column...])
                    guard let range = rest.range(of: ".alert(") else { break }
                    column += rest.distance(from: rest.startIndex, to: range.upperBound)
                    inAlert = true
                    depth = 1
                    exempt.insert(index)
                    continue
                }
                exempt.insert(index)
                switch characters[column] {
                case "(", "{": depth += 1
                case ")", "}": depth -= 1
                default: break
                }
                if depth == 0, !trailerFollows(line: index, column: column + 1) {
                    inAlert = false
                }
                column += 1
            }
            if inAlert { exempt.insert(index) }
        }
        return exempt
    }
}

/// Finds `.onTapGesture`, `.contextMenu` and `.gesture(` uses whose modifier
/// chain has no `.recordedGesture(`. A chain is the run of lines around the gesture that
/// are either indented deeper (closure bodies) or sit at the gesture's own
/// indentation and start with `.` (further modifiers), `}` (a closure
/// end) or `)` (the end of a wrapped argument list). The recorded modifier
/// must be at that same indentation. Today's
/// tree has no false positives under this rule; a gesture inside a view
/// builder with its recorder on another chain would need restructuring, not
/// an exemption.
enum GestureScan {
    typealias Violation = PlainControlScan.Violation

    private static func indent(_ line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    static func violations(in source: String) -> [Violation] {
        let lines = source.components(separatedBy: .newlines)
        var found: [Violation] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            // Both `.onTapGesture(perform:)` and the trailing-closure form.
            guard
                trimmed.contains(".onTapGesture") || trimmed.contains(".contextMenu")
                    || trimmed.contains(".gesture(")
            else { continue }
            let level = indent(line)
            func inChain(_ other: String) -> Bool {
                let t = other.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { return true }
                if indent(other) > level { return true }
                // `)` closes a multi-line argument list the formatter wrapped.
                return indent(other) == level
                    && (t.hasPrefix(".") || t.hasPrefix("}") || t.hasPrefix(")"))
            }
            func recorded(_ other: String) -> Bool {
                indent(other) == level && other.trimmingCharacters(in: .whitespaces).hasPrefix(".recordedGesture(")
            }
            var isRecorded = false
            var cursor = index + 1
            while cursor < lines.count, inChain(lines[cursor]) {
                if recorded(lines[cursor]) { isRecorded = true; break }
                cursor += 1
            }
            cursor = index - 1
            while !isRecorded, cursor >= 0, inChain(lines[cursor]) {
                if recorded(lines[cursor]) { isRecorded = true; break }
                cursor -= 1
            }
            if !isRecorded { found.append(Violation(number: index + 1, text: trimmed)) }
        }
        return found
    }
}
