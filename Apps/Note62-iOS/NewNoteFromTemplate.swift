import SharedUI
import SwiftUI
import ThemeKit

/// "New Note from Template" with the templates of the vault; nothing when the vault has none.
struct TemplateMenu: View {
    let templates: [TemplateItem]
    let choose: (TemplateItem) -> Void

    var body: some View {
        if !templates.isEmpty {
            Menu("New Note from Template", icon: .note) {
                ForEach(templates) { template in
                    Button {
                        choose(template)
                    } label: {
                        Text(verbatim: template.name)
                    }
                }
            }
        }
    }
}

/// Asks for the name of a note from a template or of a diagram, as the Mac does (`NewItemSheet`): Create writes and opens it,
/// Cancel creates nothing.
private struct TemplateNoteSheet: View {
    @Bindable var model: NewItemModel
    let show: @MainActor (_ make: @MainActor () async -> String?) async -> Bool
    @State private var selection: TextSelection?
    @FocusState private var nameFocused: Bool
    @AppStorage("viewMode") private var mode = ViewMode.editor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $model.name, selection: $selection)
                        .focused($nameFocused)
                        .onSubmit(create)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.messages, id: \.self) { Label($0, icon: .alert) }
                    }
                    .foregroundStyle(palette.danger)
                }
            }
            .flatForm()
            .navigationTitle(title)
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                FlatToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: create)
                        .disabled(!model.canCreate)
                }
            }
        }
        .presentationDetents([.medium])
        .flatSheet()
        // The suggested name is selected, so typing replaces it.
        .task {
            nameFocused = true
            selection = TextSelection(range: model.name.startIndex..<model.name.endIndex)
        }
    }

    private var title: LocalizedStringKey {
        switch model.kind {
        case .diagram: "New Diagram"
        case .newTemplate: "New Template"
        case .saveAsTemplate: "Save as Template"
        case .note, .template: "New Note"
        }
    }

    private func create() {
        guard model.canCreate else { return }
        Task {
            let made = await show {
                let path = await model.create()
                // The note is there to be written in, with the caret where the template puts it.
                if path != nil { mode = .editor }
                return path
            }
            if made { dismiss() }
        }
    }
}

extension View {
    /// The name dialog of a note from a template while `model` is set; `show` shows the note that was made.
    func templateNoteSheet(
        _ model: Binding<NewItemModel?>,
        show: @escaping @MainActor (_ make: @MainActor () async -> String?) async -> Bool
    ) -> some View {
        sheet(item: model) { TemplateNoteSheet(model: $0, show: show) }
    }
}
