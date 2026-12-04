import SwiftUI
import UIModel

// Card building blocks of the diagnostics window. The settings window uses
// native grouped forms since 2026-10-01; these stay for `DiagnosticsView`.

/// One settings page: a scrollable column of cards. Every page gets a
/// ScrollView — without it the info page clipped its lower half and offered
/// no way to reach it.
///
/// Internal rather than private: `DiagnosticsView` reuses this and the three
/// primitives below it rather than carrying a second, parallel copy of the
/// same card language.
struct SettingsTab<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsWindowLayout.cardSpacing) { content }
                .padding(SettingsWindowLayout.contentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One bounded topic on a page: title, optional explanation, rows. The card
/// is the only frame the settings draw — the window itself stays frameless
/// dark, which is what removed the old double border.
struct SettingsCard<Content: View>: View {
    var title: String?
    var explanation: String?
    @ViewBuilder var content: Content

    init(
        title: String? = nil, explanation: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.explanation = explanation
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).settingsSectionTitle() }
            if let explanation { Text(explanation).settingsExplanation() }
            content
        }
        .padding(SettingsWindowLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            .white.opacity(GlassFill.card),
            in: RoundedRectangle(
                cornerRadius: SettingsWindowLayout.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: SettingsWindowLayout.cardCornerRadius, style: .continuous
            )
            .stroke(.white.opacity(GlassEdge.hairline), lineWidth: 1)
        }
    }
}

/// Hairline between rows inside a card.
struct SettingsRowDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(GlassEdge.hairline)).frame(height: 1)
    }
}

/// The window wears the panel's near-black, where the default label grays read
/// washed out; both text roles come from the panel palette instead. One size
/// scale for the whole window, defined in `SettingsWindowLayout.FontSize`.
extension View {
    func settingsSectionTitle() -> some View {
        font(.system(size: SettingsWindowLayout.FontSize.sectionTitle, weight: .semibold))
            .foregroundStyle(PanelPalette.text)
    }

    func settingsExplanation() -> some View {
        font(.system(size: SettingsWindowLayout.FontSize.explanation))
            .foregroundStyle(PanelPalette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsLabeledRow: View {
    let label: String
    let value: String
    /// Long, unbreakable values (a relay path, a backup file name) are
    /// truncated in the middle rather than at the end, so the part that
    /// identifies them survives. Nil lets the value wrap instead.
    var truncation: Text.TruncationMode?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: SettingsWindowLayout.FontSize.row))
                .foregroundStyle(PanelPalette.secondaryText)
                .frame(width: SettingsWindowLayout.labelColumnWidth, alignment: .leading)
            value(with: truncation)
            Spacer(minLength: 0)
        }
        .frame(minHeight: SettingsWindowLayout.rowMinHeight)
    }

    @ViewBuilder private func value(with truncation: Text.TruncationMode?) -> some View {
        let text = Text(value)
            .font(.system(size: SettingsWindowLayout.FontSize.row))
            .foregroundStyle(PanelPalette.text)
        if let truncation {
            text.lineLimit(1)
                .truncationMode(truncation)
                .textSelection(.enabled)
                // The full value is one hover away even when it is shortened.
                .help(value)
        } else {
            text.fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
