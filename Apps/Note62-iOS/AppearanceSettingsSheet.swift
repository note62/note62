import SharedUI
import SwiftUI

/// The look of the app (docs/09): light, dark or as the system, and the appearance of the note surface (the editor
/// and the preview), which can differ from the one of the app. The choice is global, like on the Mac, and applies
/// at once.
struct AppearanceSettingsSheet: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: Binding(get: { appearance.settings.mode }, set: setMode)) {
                        ForEach(AppearanceMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    Picker(
                        "Note Surface", selection: Binding(get: { appearance.settings.noteSurface }, set: setSurface)
                    ) {
                        ForEach(NoteSurface.allCases) { surface in Text(surface.title).tag(surface) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Note Surface")
                } footer: {
                    Text("The editor and the preview can be light in a dark app and the other way round.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func setMode(_ mode: AppearanceMode) { appearance.setMode(mode) }
    private func setSurface(_ surface: NoteSurface) { appearance.setNoteSurface(surface) }
}

extension AppearanceMode {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension NoteSurface {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .followApp: "Same as App"
        case .light: "Always Light"
        case .dark: "Always Dark"
        }
    }
}
