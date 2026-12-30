import IconKit
import IconKitUI
import SwiftUI
import ThemeKit

/// The window of the Share extension "Add to WebClips" (docs/10): the title (editable), the tags, the address as a
/// preview, and Cancel / Save. The colors are the palette of the theme (`SharePalette`), like the windows of the app.
struct ShareView: View {
    @Bindable var model: ShareModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var titleFocused: Bool

    private var palette: SharePalette { SharePalette(scheme, contrast) }

    var body: some View {
        let palette = palette
        VStack(alignment: .leading, spacing: 12) {
            header(palette)
            switch model.phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 90)
            case .nothing:
                message(Text("Nothing to add: the shared content has no web address."), palette)
            case .ready:
                form(palette)
            }
            if !model.hasMailbox {
                message(Text("Sharing to Note62 is not set up in this build."), palette)
            }
            if let failure = model.failure {
                message(Text(verbatim: failure), palette)
            }
            buttons(palette)
        }
        .padding(16)
        .frame(width: 420)
        .background(palette.background)
        .foregroundStyle(palette.text)
        .tint(palette.accent)
        .task { titleFocused = true }
    }

    private func header(_ palette: SharePalette) -> some View {
        HStack(spacing: 8) {
            AppIconView(.link, size: 16).foregroundStyle(palette.accent)
            Text("Add to WebClips").font(palette.font(15, .semibold))
        }
    }

    private func form(_ palette: SharePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            field("Title", icon: .edit, palette) {
                TextField("Title", text: $model.draft.title)
                    .focused($titleFocused)
                    .onSubmit { model.save() }
            }
            if model.articlePreview != nil {
                ArticleChoice(savesArticle: $model.draft.savesArticle, palette: palette)
            }
            field("Tags", icon: .tag, palette) {
                TextField("Tags (optional)", text: $model.draft.tagsText)
                    .onSubmit { model.save() }
            }
            HStack(spacing: 6) {
                AppIconView(.globe, size: 12)
                Text(model.draft.url).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            .font(palette.font(11))
            .foregroundStyle(palette.muted)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Address"))
            if let selection = model.draft.selection {
                HStack(alignment: .top, spacing: 6) {
                    AppIconView(.quote, size: 12)
                    Text(selection).lineLimit(3).truncationMode(.tail)
                }
                .font(palette.font(11))
                .foregroundStyle(palette.muted)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Selected text"))
            }
            if model.draft.savesArticle, let article = model.articlePreview {
                HStack(alignment: .top, spacing: 6) {
                    AppIconView(.note, size: 12)
                    Text(verbatim: article).lineLimit(8).truncationMode(.tail)
                }
                .font(palette.font(11))
                .foregroundStyle(palette.muted)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Article"))
            }
        }
    }

    private func field<Content: View>(
        _ label: LocalizedStringKey, icon: AppIcon, _ palette: SharePalette, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(label)
            } icon: {
                AppIconView(icon, size: 12)
            }
            .font(palette.font(11, .medium))
            .foregroundStyle(palette.muted)
            content().textFieldStyle(.roundedBorder)
        }
    }

    private func message(_ text: Text, _ palette: SharePalette) -> some View {
        HStack(alignment: .top, spacing: 6) {
            AppIconView(.alert, size: 12)
            text
        }
        .font(palette.font(12))
        .foregroundStyle(palette.muted)
    }

    private func buttons(_ palette: SharePalette) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
            Button("Save") { model.save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSave)
        }
    }
}
