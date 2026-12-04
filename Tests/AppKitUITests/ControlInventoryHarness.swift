import AppKit
import SwiftUI
import XCTest
@testable import AppKitUI
import UIModel

/// The checklist for one rendered surface: which controls appeared, which the
/// test exercised, and whether each is in `ControlCatalog`. `verify()` runs
/// in a teardown block and fails naming every rendered control the test
/// never performed or asserted on, so a new control without a test fails.
@MainActor
final class ControlInventorySheet {
    let surface: ControlSurface
    let records: [String: ControlRecord]
    private(set) var exercised: Set<String> = []
    /// Set by `assertExactly` or `expectNoControls`; without one of them the
    /// sheet has no expectation and `verify()` fails rather than passing on
    /// an empty or unexamined set.
    private(set) var hasExpectation = false
    /// Keeps the hosting window alive until teardown.
    private var window: NSWindow?

    init(surface: ControlSurface, records: [String: ControlRecord], window: NSWindow? = nil) {
        self.surface = surface
        self.records = records
        self.window = window
    }

    var ids: Set<String> { Set(records.keys) }

    /// The rendered set must be exactly `expected` (plus any of `optional`).
    func assertExactly(
        _ expected: Set<String>, optional: Set<String> = [],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        hasExpectation = true
        let missing = expected.subtracting(ids)
        let unknown = ids.subtracting(expected).subtracting(optional)
        XCTAssertTrue(missing.isEmpty, "controls missing: \(missing.sorted())", file: file, line: line)
        XCTAssertTrue(
            unknown.isEmpty,
            "controls without an inventory entry: \(unknown.sorted())", file: file, line: line)
    }

    /// This state shows no control at all.
    func expectNoControls(file: StaticString = #filePath, line: UInt = #line) {
        hasExpectation = true
        XCTAssertTrue(ids.isEmpty, "unexpected controls: \(ids.sorted())", file: file, line: line)
    }

    /// Runs the control's action; the caller asserts the effect.
    func perform(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let record = records[id] else {
            return XCTFail("\(id) not shown", file: file, line: line)
        }
        XCTAssertTrue(record.isEnabled, "\(id) is disabled; use assertDisabled", file: file, line: line)
        exercised.insert(id)
        record.perform()
    }

    func assertPresents(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        exercised.insert(id)
        guard case .presents(let what)? = records[id]?.kind else {
            return XCTFail("\(id) must present a sheet or confirmation", file: file, line: line)
        }
        XCTAssertFalse(what.isEmpty, file: file, line: line)
    }

    func assertLink(
        _ id: String, _ destination: URL,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        exercised.insert(id)
        guard case .link(let url)? = records[id]?.kind else {
            return XCTFail("\(id) must be a link", file: file, line: line)
        }
        XCTAssertEqual(url, destination, file: file, line: line)
    }

    /// Shown, but not usable in this state. Performing it must change nothing.
    func assertDisabled(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        exercised.insert(id)
        guard let record = records[id] else {
            return XCTFail("\(id) not shown", file: file, line: line)
        }
        XCTAssertFalse(record.isEnabled, "\(id) is enabled", file: file, line: line)
    }

    /// Everything `verify()` would report. Empty when the sheet is complete.
    func problems() -> [String] {
        var problems: [String] = []
        if !hasExpectation {
            problems.append("no assertExactly or expectNoControls on this sheet")
        }
        for id in ids.sorted() {
            guard let entry = ControlCatalog.entry(for: id, surface: surface) else {
                problems.append("\(id) is not in ControlCatalog.\(surface.rawValue)")
                continue
            }
            if let record = records[id], record.kind.catalogKind != entry.kind {
                problems.append(
                    "\(id) is recorded as \(record.kind.catalogKind.rawValue) "
                        + "but catalogued as \(entry.kind.rawValue)")
            }
            if !exercised.contains(id) {
                problems.append("\(id) was rendered but never exercised")
            }
        }
        return problems
    }

    func verify(file: StaticString = #filePath, line: UInt = #line) {
        let problems = problems()
        XCTAssertTrue(
            problems.isEmpty,
            "control inventory incomplete:\n"
                + problems.joined(separator: "\n"), file: file, line: line)
        window?.close()
        window = nil
    }
}

extension XCTestCase {
    /// Renders `view` in a real window with a recorder and returns the sheet.
    /// `verify()` is registered as a teardown block, so forgetting a control
    /// fails the test that rendered it.
    @MainActor
    func inventory<V: View>(
        _ view: V, surface: ControlSurface, size: NSSize,
        settle: TimeInterval = 0.3,
        file: StaticString = #filePath, line: UInt = #line
    ) -> ControlInventorySheet {
        let recorder = ControlRecorder()
        let host = NSHostingView(
            rootView:
                view
                .environment(\.controlRecorder, recorder)
                .frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        // The test owns the window; AppKit must not release it again on close.
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        let sheet = ControlInventorySheet(surface: surface, records: recorder.records, window: window)
        addTeardownBlock { @MainActor in sheet.verify(file: file, line: line) }
        return sheet
    }
}
