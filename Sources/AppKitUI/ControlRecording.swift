import SwiftUI
import UIModel

// Every control a user can operate (settings, onboarding, panel rail, session
// board, usage overview) declares a stable id and reports itself to a
// recorder when one is installed. The inventory tests render every surface
// with a recorder, compare the recorded ids against `ControlCatalog`, and
// perform each one; the source rule test fails when a view uses a plain
// Button, Toggle, Picker or Link instead. The app never installs a recorder.

/// What a control does when used.
enum ControlKind: Equatable {
    /// Calls an action or changes model state.
    case action
    /// Flips a setting.
    case toggle
    /// Chooses one of several values.
    case picker
    /// Opens a sheet or a confirmation, named for the test report.
    case presents(String)
    /// Opens a web page in the browser.
    case link(URL)

    /// The catalog's classification of this kind.
    var catalogKind: ControlCatalogKind {
        switch self {
        case .action: return .action
        case .toggle: return .toggle
        case .picker: return .picker
        case .presents: return .presents
        case .link: return .link
        }
    }
}

struct ControlRecord {
    let id: String
    let title: String
    let kind: ControlKind
    /// False when the control is shown but cannot be used right now
    /// (e.g. „Öffnen“ on a row without a window).
    var isEnabled: Bool = true
    let perform: () -> Void

    init(
        id: String, title: String, kind: ControlKind, isEnabled: Bool = true,
        perform: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.isEnabled = isEnabled
        self.perform = perform
    }
}

/// Collects the controls a surface shows. Tests install one; the app does not.
final class ControlRecorder {
    private(set) var records: [String: ControlRecord] = [:]
    func record(_ record: ControlRecord) { records[record.id] = record }
}

private struct ControlRecorderKey: EnvironmentKey {
    static let defaultValue: ControlRecorder? = nil
}

extension EnvironmentValues {
    var controlRecorder: ControlRecorder? {
        get { self[ControlRecorderKey.self] }
        set { self[ControlRecorderKey.self] = newValue }
    }
}

// MARK: - Panel controls

/// A panel button with a custom label. Button style, `.disabled`, `.help`
/// and accessibility modifiers are applied by the caller exactly as on a
/// plain `Button`; only the recording is added.
struct PanelButton<Label: View>: View {
    let title: String
    let id: String
    var kind: ControlKind = .action
    /// Shown but not usable; recorded as such and passed to `.disabled`.
    var disabled = false
    let action: () -> Void
    let label: () -> Label
    @Environment(\.controlRecorder) private var recorder

    init(
        title: String, id: String, kind: ControlKind = .action, disabled: Bool = false,
        action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label
    ) {
        self.title = title
        self.id = id
        self.kind = kind
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action, label: label)
            .disabled(disabled)
            .onAppear {
                recorder?.record(
                    .init(
                        id: id, title: title, kind: kind,
                        isEnabled: !disabled, perform: action))
            }
    }
}

extension PanelButton where Label == Text {
    /// A text button; `title` is both the label and the recorded name.
    init(
        _ title: String, id: String, kind: ControlKind = .action, disabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(title: title, id: id, kind: kind, disabled: disabled, action: action) {
            Text(title)
        }
    }
}

/// The small symbol-only chrome buttons of the panel headers. `title` is the
/// help text and the accessibility label.
struct PanelIconButton: View {
    let systemImage: String
    let title: String
    let id: String
    var fontSize: CGFloat = 9
    var side: CGFloat = 16
    let action: () -> Void
    @Environment(\.controlRecorder) private var recorder

    init(
        systemImage: String, title: String, id: String, fontSize: CGFloat = 9,
        side: CGFloat = 16, action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.title = title
        self.id = id
        self.fontSize = fontSize
        self.side = side
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(PanelPalette.secondaryText)
                .frame(width: side, height: side)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .onAppear {
            recorder?.record(.init(id: id, title: title, kind: .action, perform: action))
        }
    }
}

extension View {
    /// Records a control that is not a `Button`: a tap gesture, a context-menu
    /// entry, an option-click. The gesture itself stays where it is; this only
    /// makes it visible to the inventory with the same closure it runs.
    /// `present: false` records nothing, for entries the view does not show.
    func recordedGesture(
        id: String, title: String, kind: ControlKind = .action,
        present: Bool = true, isEnabled: Bool = true,
        perform: @escaping () -> Void
    ) -> some View {
        modifier(
            RecordedGesture(
                id: id, title: title, kind: kind, present: present,
                isEnabled: isEnabled, perform: perform))
    }
}

private struct RecordedGesture: ViewModifier {
    let id: String
    let title: String
    let kind: ControlKind
    let present: Bool
    let isEnabled: Bool
    let perform: () -> Void
    @Environment(\.controlRecorder) private var recorder

    func body(content: Content) -> some View {
        content.onAppear {
            guard present else { return }
            recorder?.record(
                .init(
                    id: id, title: title, kind: kind,
                    isEnabled: isEnabled, perform: perform))
        }
    }
}
