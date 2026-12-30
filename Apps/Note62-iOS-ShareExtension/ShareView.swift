import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import VaultKit

/// The window of the Share extension on the iPhone and the iPad (docs/10): the title, the place, the tags, a comment,
/// what is shared, and Cancel / Save. The buttons are the flat ones of the app (docs/09): there is no navigation
/// bar, whose buttons the system would put on glass plates.
struct ShareView: View {
    @Bindable var model: ShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = SharePalette(scheme, contrast)
        VStack(spacing: 0) {
            header(palette)
            Form {
                if !model.hasMailbox {
                    message(Text("Sharing to Note62 is not set up in this build."))
                }
                if let failure = model.failure {
                    message(Text(verbatim: failure))
                }
                ForEach(model.leftOut, id: \.self) { refusal in
                    message(reason(refusal))
                }
                if model.phase == .ready, !model.placeTakesContent {
                    message(Text("This place is a locked folder, which takes no files. Choose another place."))
                }
                switch model.phase {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .nothing:
                    message(Text("Nothing to add: the shared content has no web address, no text and no file."))
                case .ready:
                    fields(palette)
                    preview(palette)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(palette.background)
        .foregroundStyle(palette.text)
        .tint(palette.accent)
    }

    private func header(_ palette: SharePalette) -> some View {
        HStack(spacing: 8) {
            Button("Cancel") { model.cancel() }
                .buttonStyle(AppButtonStyle(.text, colors: palette.buttons))
                .keyboardShortcut(.cancelAction)
            Text("Add to Note62")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Button("Save") { model.save() }
                .buttonStyle(AppButtonStyle(.primary, colors: palette.buttons))
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
    }

    private func fields(_ palette: SharePalette) -> some View {
        Section {
            TextField("Title", text: $model.draft.title)
            if model.articlePreview != nil {
                ArticleChoice(savesArticle: $model.draft.savesArticle, palette: palette)
            }
            HStack(spacing: 8) {
                Text("Place")
                Spacer()
                Menu {
                    Button("Inbox") { model.place = .inbox }
                    Button("WebClips") { model.place = .webClips }
                    ForEach(model.folders, id: \.self) { folder in
                        Button {
                            model.place = .folder(folder)
                        } label: {
                            Text(verbatim: folder)
                        }
                    }
                } label: {
                    placeName
                }
                .buttonStyle(AppButtonStyle(.secondary, colors: palette.buttons))
                .accessibilityLabel(Text("Place"))
                .accessibilityValue(placeName)
            }
            TextField("Tags (optional)", text: $model.draft.tagsText)
                .textInputAutocapitalization(.never)
            TextField("Comment (optional)", text: $model.draft.comment, axis: .vertical)
                .lineLimit(2...6)
        }
    }

    private var placeName: Text {
        switch model.place {
        case .inbox: Text("Inbox")
        case .webClips: Text("WebClips")
        case .folder(let folder): Text(verbatim: folder)
        }
    }

    @ViewBuilder private func preview(_ palette: SharePalette) -> some View {
        Section {
            if model.isWebClip {
                quoted(.globe, Text(verbatim: model.draft.url), label: Text("Address"), lines: 2)
                if let selection = model.draft.selection {
                    quoted(.quote, Text(verbatim: selection), label: Text("Selected text"), lines: 4)
                }
                if model.draft.savesArticle, let article = model.articlePreview {
                    quoted(.note, Text(verbatim: article), label: Text("Article"), lines: 8)
                }
            } else if model.files.isEmpty, let text = model.draft.text {
                quoted(.quote, Text(verbatim: String(text.prefix(2000))), label: Text("Text"), lines: 8)
            }
            ForEach(Array(model.files.enumerated()), id: \.offset) { _, name in
                quoted(.attachment, Text(verbatim: name), label: Text("File"), lines: 1)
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

    private func reason(_ refusal: ShareFileRefusal) -> Text {
        switch refusal {
        case .tooMany: Text("Only 20 files can be shared at once; the others are left out.")
        case .tooLarge: Text("A file bigger than 256 MB is left out.")
        case .tooLargeTogether: Text("Files over 512 MB in total are left out.")
        case .unsupported: Text("A file that cannot be attached is left out.")
        }
    }

    private func message(_ text: Text) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert, size: 14)
            text.font(.footnote)
        }
    }
}
