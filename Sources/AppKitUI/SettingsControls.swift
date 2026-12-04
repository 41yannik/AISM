import SwiftUI

// The settings and onboarding pages use only these recorded controls
// (operator rule 2026-10-01: every control has a function and visibly
// changes something). They are the form-styled front of the shared
// recorder in ControlRecording.swift; the panel surfaces use `PanelButton`,
// `PanelIconButton` and `.recordedGesture` from the same file.
// SettingsControlInventoryTests renders every page with a recorder, compares
// the controls against the expected list and performs each one;
// SettingsRulesTests fails when a page uses a plain Button, Toggle, Picker or
// Link instead.

typealias SettingsControlKind = ControlKind
typealias SettingsControlRecord = ControlRecord
typealias SettingsControlRecorder = ControlRecorder

extension EnvironmentValues {
    /// The recorder under its original name; the same value as `controlRecorder`.
    var settingsControlRecorder: ControlRecorder? {
        get { controlRecorder }
        set { controlRecorder = newValue }
    }
}

struct SettingsButton: View {
    let title: String
    let id: String
    var role: ButtonRole?
    var kind: SettingsControlKind = .action
    var prominent = false
    /// Shows only this symbol; `title` becomes its accessibility label.
    var systemImage: String?
    let action: () -> Void
    @Environment(\.settingsControlRecorder) private var recorder

    init(
        _ title: String, id: String, role: ButtonRole? = nil,
        kind: SettingsControlKind = .action, prominent: Bool = false,
        systemImage: String? = nil, action: @escaping () -> Void
    ) {
        self.title = title
        self.id = id
        self.role = role
        self.kind = kind
        self.prominent = prominent
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Group {
            if let systemImage {
                Button(role: role, action: action) { Image(systemName: systemImage) }
                    .buttonStyle(.borderless)
                    .help(title)
                    .accessibilityLabel(title)
            } else if prominent {
                Button(title, role: role, action: action).buttonStyle(GlassProminentButtonStyle())
            } else {
                Button(title, role: role, action: action)
            }
        }
        .onAppear {
            recorder?.record(.init(id: id, title: title, kind: kind, perform: action))
        }
    }
}

struct SettingsToggle: View {
    let title: String
    let id: String
    @Binding var isOn: Bool
    @Environment(\.settingsControlRecorder) private var recorder

    init(_ title: String, id: String, isOn: Binding<Bool>) {
        self.title = title
        self.id = id
        self._isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
            .onAppear {
                let binding = $isOn
                recorder?.record(
                    .init(
                        id: id, title: title, kind: .toggle,
                        perform: { binding.wrappedValue.toggle() }))
            }
    }
}

struct SettingsPicker<Value: Hashable>: View {
    let title: String
    let id: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    @Environment(\.settingsControlRecorder) private var recorder

    init(
        _ title: String, id: String, selection: Binding<Value>,
        options: [(value: Value, label: String)]
    ) {
        self.title = title
        self.id = id
        self._selection = selection
        self.options = options
    }

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.value) { option in
                Text(option.label).tag(option.value)
            }
        }
        .onAppear {
            let binding = $selection
            let values = options.map(\.value)
            // Performing a picker chooses the next value, so a test sees
            // the setting change.
            recorder?.record(
                .init(
                    id: id, title: title, kind: .picker,
                    perform: {
                        guard let index = values.firstIndex(of: binding.wrappedValue),
                            values.count > 1
                        else { return }
                        binding.wrappedValue = values[(index + 1) % values.count]
                    }))
        }
    }
}

struct SettingsLink: View {
    let title: String
    let id: String
    let destination: URL
    /// Runs just before the link opens, e.g. to hand the foreground to the
    /// browser.
    let willOpen: () -> Void
    @Environment(\.settingsControlRecorder) private var recorder

    init(_ title: String, id: String, destination: URL, willOpen: @escaping () -> Void = {}) {
        self.title = title
        self.id = id
        self.destination = destination
        self.willOpen = willOpen
    }

    var body: some View {
        Link(title, destination: destination)
            .environment(
                \.openURL,
                OpenURLAction { _ in
                    willOpen()
                    return .systemAction
                }
            )
            .onAppear {
                recorder?.record(.init(id: id, title: title, kind: .link(destination), perform: {}))
            }
    }
}
