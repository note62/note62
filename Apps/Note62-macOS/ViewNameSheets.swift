import SharedUI
import SwiftUI
import ThemeKit

/// The name of a view to save ("Save View…", "Save As…").
struct SaveViewSheet: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var failure: String?
    /// The name is taken by another view; the next save replaces it.
    @State private var replacing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save View").chromeFont(14, .semibold)
            TextField("Name", text: $name).modifier(QueryFieldStyle(width: 320)).onSubmit { save() }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").chromeFont(12).foregroundStyle(
                    chrome.dangerText)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button(replacing ? "Replace" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .background(chrome.chrome)
        .onAppear { name = session.openView?.name ?? "" }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            try session.saveOpenView(as: trimmed, replacing: replacing)
            dismiss()
        } catch ViewSaveError.exists {
            replacing = true
            failure = String(localized: "A view with this name exists. Replace it?")
        } catch {
            failure = ViewText.message(error)
        }
    }
}

/// The new name of a saved view.
struct RenameViewSheet: View {
    let session: VaultSession
    let name: String
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename View").chromeFont(14, .semibold)
            TextField("Name", text: $newName).modifier(QueryFieldStyle(width: 320)).onSubmit { rename() }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").chromeFont(12).foregroundStyle(
                    chrome.dangerText)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Rename") { rename() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .background(chrome.chrome)
        .onAppear { newName = name }
    }

    private func rename() {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            try session.renameSavedView(name, to: trimmed)
            dismiss()
        } catch ViewSaveError.exists {
            failure = String(localized: "A view with this name exists.")
        } catch {
            failure = ViewText.message(error)
        }
    }
}
