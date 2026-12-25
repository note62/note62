import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import VaultKit

/// The window of the Share extension on the iPhone and the iPad (docs/10): the title, the place, the tags, a comment,
/// what is shared, and Cancel / Save.
struct ShareView: View {
    @Bindable var model: ShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = SharePalette(scheme, contrast)
        NavigationStack {
            Form {
                if !model.hasMailbox {
                    message(Text("Sharing to Note62 is not set up in this build."))
                }
                if let failure = model.failure {
                    message(Text(verbatim: failure))
                }
                switch model.phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .nothing:
                    message(Text("Nothing to add: the shared content has no web address and no text."))
                case .ready:
                    fields
                    preview(palette)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Add to Note62")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { model.save() }.disabled(!model.canSave)
                }
            }
        }
        .foregroundStyle(palette.text)
        .tint(palette.accent)
    }

    @ViewBuilder private var fields: some View {
        Section {
            TextField("Title", text: $model.draft.title)
            Picker("Place", selection: $model.place) {
                Text("Inbox").tag(ShareClipPlace.inbox)
                Text("WebClips").tag(ShareClipPlace.webClips)
                ForEach(model.folders, id: \.self) { folder in
                    Text(verbatim: folder).tag(ShareClipPlace.folder(folder))
                }
            }
            .pickerStyle(.navigationLink)
            TextField("Tags (optional)", text: $model.draft.tagsText)
                .textInputAutocapitalization(.never)
            TextField("Comment (optional)", text: $model.draft.comment, axis: .vertical)
                .lineLimit(2...6)
        }
    }

    @ViewBuilder private func preview(_ palette: SharePalette) -> some View {
        Section {
            if let text = model.draft.text {
                quoted(.quote, Text(verbatim: String(text.prefix(2000))), label: Text("Text"), lines: 8)
            } else {
                quoted(.globe, Text(verbatim: model.draft.url), label: Text("Address"), lines: 2)
                if let selection = model.draft.selection {
                    quoted(.quote, Text(verbatim: selection), label: Text("Selected text"), lines: 4)
                }
            }
        }
        .foregroundStyle(palette.muted)
    }

    private func quoted(_ icon: AppIcon, _ text: Text, label: Text, lines: Int) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(icon, size: 14)
            text.font(.footnote).lineLimit(lines)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private func message(_ text: Text) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert, size: 14)
            text.font(.footnote)
        }
    }
}
