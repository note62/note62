import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

extension FocusedValues {
    /// The dialog "New Note" of the window; the menu bar sets the model, the window shows the sheet.
    @Entry var newItem: Binding<NewItemModel?>?
}

extension EnvironmentValues {
    /// The same binding for the views inside the window (the header of the Files section).
    @Entry var newItemBinding: Binding<NewItemModel?>?
}

/// The dialog that asks for the name before a note (or a diagram) is created: Return creates it and opens it, Escape
/// and Cancel create nothing (docs/09).
struct NewItemSheet: View {
    @Bindable var model: NewItemModel
    /// Shows the detail of a new habit.
    var showHabit: (String) -> Void
    let onClose: () -> Void
    @Environment(\.chrome) private var chrome
    @FocusState private var nameFocused: Bool

    private var title: String {
        switch model.kind {
        case .note, .template: String(localized: "New Note")
        case .diagram(let language): language.paletteTitle
        case .newTemplate: String(localized: "New Template")
        case .saveAsTemplate: String(localized: "Save as Template")
        case .habit: String(localized: "New Habit")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).chromeFont(14, .semibold)
            VStack(alignment: .leading, spacing: 4) {
                Text("Name").chromeFont(12).foregroundStyle(chrome.muted)
                TextField("", text: $model.name)
                    .modifier(QueryFieldStyle(width: nil))
                    .focused($nameFocused)
                    .onSubmit(create)
                ForEach(model.messages, id: \.self) { message in
                    Label(message, icon: .alert).chromeFont(12)
                        .foregroundStyle(chrome.dangerText)
                }
            }
            if model.kind == .habit { MacHabitGoalFields(draft: $model.habit) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!model.canCreate)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(chrome.chrome)
        // The suggested name is selected, so typing replaces it.
        .onAppear { nameFocused = true }
    }

    private func create() {
        guard model.canCreate else { return }
        Task {
            guard let path = await model.create() else { return }
            onClose()
            if model.kind == .habit { showHabit(path) }
        }
    }
}
