import SwiftUI
import AppCore
import UIModel

/// Thin SwiftUI binding onto `AppModel`; no formatting logic of its own. The
/// window's native title bar already says "Diagnose" (`DiagnosticsWindowController`),
/// so the content does not repeat it as a heading — the same reasoning
/// Settings' pages do not repeat "Einstellungen".
struct DiagnosticsView: View {
    @ObservedObject var model: AppModel
    let actions: DiagnosticsActions

    var body: some View {
        DiagnosticsSectionsView(
            sections: model.diagnosticsSections,
            onRefresh: {
                // User-initiated: bypass the throttle and recompute the live
                // diagnostics too, not only the filesystem-backed health.
                model.refresh()
                Task { await model.refreshHealth(trigger: "manual", force: true) }
            },
            // The export is projected at the moment of the click, never
            // cached: it must match what the window shows right now.
            onCopy: { actions.copy(model.diagnosticsExportText()) },
            onSave: { actions.save(model.diagnosticsExportText()) }
        )
        .frame(width: SettingsWindowLayout.width, height: DiagnosticsWindowLayout.height)
        // Same dark glass as Settings: the gear opens one,
        // diagnostics opens the other, and both read as one product surface.
        .glassWindowBackground()
    }
}

/// Where the redacted report goes. The window controller supplies the
/// pasteboard and the save panel; tests supply a spy.
struct DiagnosticsActions {
    var copy: (String) -> Void
    var save: (String) -> Void
}

/// The diagnostics window's actual content: sections of label/value rows in
/// the same card language `SettingsView` established. Takes a plain snapshot
/// rather than reaching into `AppModel` directly — the same reasoning
/// `SessionBoardView` and `PanelEmptyStateView` already used, and what makes
/// this photographable by the render harness with a hand-built fixture
/// instead of a live model, a socket and a run loop.
///
/// Internal rather than private so the render harness can photograph it.
struct DiagnosticsSectionsView: View {
    let sections: [DiagnosticsSection]
    let onRefresh: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void

    var body: some View {
        SettingsTab {
            ForEach(sections) { section in
                SettingsCard(title: section.title) {
                    if section.id == "server" {
                        exportRow
                    }
                    if section.id == "health" {
                        refreshRow
                    }
                    if let notice = section.emptyNotice {
                        Text(notice).settingsExplanation()
                    } else {
                        ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { SettingsRowDivider() }
                            diagnosticsRow(row)
                        }
                    }
                }
            }
        }
    }

    private var refreshRow: some View {
        HStack {
            Spacer(minLength: 0)
            SettingsButton("Aktualisieren", id: "diagnostics.refresh", action: onRefresh)
        }
        .padding(.bottom, 4)
    }

    /// Copies or saves the support report: an allowlisted, redacted text
    /// (`DiagnosticsExport`), not a dump of this window.
    private var exportRow: some View {
        HStack {
            Text("Bericht ohne Inhalte, Pfade relativ zu ~").settingsExplanation()
            Spacer(minLength: 0)
            SettingsButton("Kopieren", id: "diagnostics.copy", action: onCopy)
            SettingsButton(
                "Sichern …", id: "diagnostics.save",
                kind: .presents("Sichern-Dialog"), action: onSave)
        }
        .padding(.bottom, 4)
    }

    /// Long, unbreakable values — a relay path, a backup file name — truncate
    /// in the middle instead of clipping silently; `SettingsLabeledRow` already
    /// puts the full value one hover away whenever `truncation` is set. A
    /// channel row gets a real layout indent under its provider row instead of
    /// two literal spaces prepended to the label string, which could not line
    /// up with anything and which VoiceOver reads as nothing at all.
    private func diagnosticsRow(_ row: DiagnosticsRow) -> some View {
        SettingsLabeledRow(label: row.label, value: row.value, truncation: .middle)
            .padding(.leading, row.indented ? DiagnosticsWindowLayout.channelIndent : 0)
    }
}
