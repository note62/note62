import IconKit
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers

/// The themes of Settings › Appearance: a card for every theme, "Import Theme…" for a `.note62theme` file (the checks
/// of the Mac) and the installed themes, which can be removed.
struct ThemeSection: View {
    let isSeparate: Bool
    /// A card was chosen: one theme for both modes.
    let didChoose: () -> Void

    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.themePalette) private var palette
    @State private var importer = ThemeImportModel()
    @State private var isImporting = false
    @State private var themeToRemove: Theme?
    @ScaledMetric private var cardWidth: CGFloat = 130

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12)], spacing: 12) {
                ForEach(appearance.themes, id: \.id) { theme in card(theme) }
                importCard
            }
            .padding(.vertical, 4)
            ForEach(appearance.themes.filter { appearance.canRemoveTheme(id: $0.id) }, id: \.id) { theme in
                LabeledContent {
                    ActionButton(title: "Remove…") { themeToRemove = theme }
                } label: {
                    Text(verbatim: theme.localizedName())
                }
            }
            ForEach(appearance.problems) { problem in problemRow(problem) }
            if !appearance.problems.isEmpty {
                ActionButton(title: "Reload Themes") { appearance.reloadUserThemes() }
            }
        } header: {
            Text("Theme")
        } footer: {
            Text("Theme grid touch hint")
        }
        .themeImportDialogs(importer)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [UTType(filenameExtension: ThemePackage.fileExtension) ?? .data]
        ) { result in
            if case .success(let file) = result { read(file) }
        }
        .alert(
            themeToRemove.map { String(localized: "Remove the theme “\($0.name)”?") } ?? "",
            isPresented: Binding(get: { themeToRemove != nil }, set: { if !$0 { themeToRemove = nil } }),
            presenting: themeToRemove
        ) { theme in
            Button("Remove", role: .destructive) { appearance.removeTheme(id: theme.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The theme is deleted from this device. If it is in use, the default theme takes its place.")
        }
    }

    /// Coordinated, so a file of a file provider is downloaded before it is read.
    private func read(_ file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var read = false
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &error) { url in
            read = true
            importer.begin(file: url, appearance: appearance)
        }
        // The importer reports a file it cannot read.
        if !read { importer.begin(file: file, appearance: appearance) }
    }

    private func card(_ theme: Theme) -> some View {
        let isSelected = !isSeparate && appearance.sharedThemeID == theme.id
        return Button {
            appearance.selectForBothModes(theme: theme.id)
            didChoose()
        } label: {
            cardBody(isSelected: isSelected, dashed: false) {
                WindowPreview(
                    left: ThemePreviewColors(theme: theme, appearance: .light),
                    right: ThemePreviewColors(theme: theme, appearance: .dark))
            } title: {
                Text(verbatim: theme.localizedName())
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var importCard: some View {
        Button {
            isImporting = true
        } label: {
            cardBody(isSelected: false, dashed: true) {
                AppIconView(.add, size: 20)
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } title: {
                Text("Import Theme…")
            }
        }
        .buttonStyle(.plain)
    }

    private func cardBody(
        isSelected: Bool, dashed: Bool, @ViewBuilder preview: () -> some View, title: () -> Text
    ) -> some View {
        let shape = palette.rect(8)
        return VStack(spacing: 6) {
            preview()
                .aspectRatio(1.6, contentMode: .fit)
                .clipShape(shape)
                .padding(3)
                .overlay(
                    shape.inset(by: -0.5)
                        .stroke(
                            isSelected ? palette.accent : palette.border,
                            style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: dashed ? [4, 3] : [])))
            title()
                .font(.footnote.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(palette.text)
                .multilineTextAlignment(.center)
        }
        .contentShape(Rectangle())
    }

    /// A theme folder that did not load, or only without its `preview.css`: what is wrong, in words.
    private func problemRow(_ problem: ThemeProblem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                if let notice = problem.notice {
                    Text(verbatim: notice)
                } else {
                    Text("The theme “\(problem.folder)” was not loaded.")
                }
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            .font(.callout.weight(.medium))
            ForEach(problem.issues, id: \.self) { issue in
                Text(issue)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.muted)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The options a theme offers (docs/14), one control for each type.
struct ThemeOptionsSection: View {
    let theme: Theme
    @Environment(AppearanceModel.self) private var appearance

    var body: some View {
        if !theme.options.isEmpty {
            Section {
                ForEach(theme.options, id: \.id) { option in
                    ThemeOptionRow(option: option, theme: theme)
                        // the strength of the tint has no effect while the tint is off
                        .disabled(
                            option.id == "chromeAmount"
                                && appearance.options(of: theme)["tintedChrome"]?.boolValue == false)
                }
                ActionButton(title: "Reset Options") { appearance.resetOptions(of: theme) }
            } header: {
                Text("Options of “\(theme.localizedName())”")
            }
        }
    }
}

private struct ThemeOptionRow: View {
    let option: ThemeOption
    let theme: Theme
    @Environment(AppearanceModel.self) private var appearance

    private var value: OptionValue { appearance.options(of: theme)[option.id] ?? option.defaultValue }
    private var label: String { option.label.resolved() }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            if let hint = option.hint?.resolved() {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch option.kind {
        case .toggle:
            Toggle(label, isOn: binding(get: { $0.boolValue ?? false }, set: { .bool($0) }))
        case .slider(let low, let high, let step, _):
            Text(label)
            let number = binding(get: { $0.numberValue ?? low }, set: { .number($0) })
            Group {
                if let step {
                    Slider(value: number, in: low...high, step: step) { Text(label) }
                } else {
                    Slider(value: number, in: low...high) { Text(label) }
                }
            }
        case .color:
            ColorPicker(
                label,
                selection: Binding(
                    get: { RGBA(hex: value.stringValue ?? "")?.color ?? .accentColor },
                    set: {
                        if let color = $0.rgba { appearance.setOption(option.id, to: .string(color.hex), theme: theme) }
                    }
                ), supportsOpacity: false)
        case .select(let choices, _):
            Picker(label, selection: binding(get: { $0.stringValue ?? "" }, set: { .string($0) })) {
                ForEach(choices, id: \.id) { choice in Text(verbatim: choice.label.resolved()).tag(choice.id) }
            }
        case .folders:
            Text(label)
            FolderListField(label: label, stored: value.foldersValue ?? []) {
                appearance.setOption(option.id, to: .strings($0), theme: theme)
            }
        }
    }

    private func binding<T>(get: @escaping (OptionValue) -> T, set: @escaping (T) -> OptionValue) -> Binding<T> {
        Binding(
            get: { get(value) },
            set: { appearance.setOption(option.id, to: set($0), theme: theme) })
    }
}

/// A list of folders typed as text; the text is kept while typing and reported on every change.
struct FolderListField: View {
    let label: String
    let stored: [String]
    let onChange: ([String]) -> Void
    @State private var text = ""

    var body: some View {
        TextField("Folders, separated by commas", text: $text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel(Text(label))
            .onAppear { text = stored.joined(separator: ", ") }
            // The list can change under the field (Reset Appearance); the text then shows the new one.
            .onChange(of: stored) {
                if stored != FolderListText.folders(in: text) { text = stored.joined(separator: ", ") }
            }
            .onChange(of: text) { onChange(FolderListText.folders(in: text)) }
    }
}
