import SharedUI
import SwiftUI

/// ⌘O: fuzzy search in the names, aliases and paths of the notes (the same `QuickOpenModel` as the Mac). Return opens
/// the first note; when nothing matches, the row below the field creates a note with the typed name.
struct QuickOpenSheet: View {
    let session: VaultSession
    /// The note column is on screen: choosing its note again opens nothing.
    let noteIsShown: Bool
    /// What the sheet ended with.
    enum Outcome {
        /// A note was opened: the note column comes forward.
        case note
        /// A file for Quick Look was chosen; the window opens it.
        case file(String)
        case nothing
    }

    /// Called when the sheet is done.
    let finish: (Outcome) -> Void
    @State private var model: QuickOpenModel
    @FocusState private var focused: Bool
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, noteIsShown: Bool, finish: @escaping (Outcome) -> Void) {
        self.session = session
        self.noteIsShown = noteIsShown
        self.finish = finish
        _model = State(initialValue: QuickOpenModel(recents: session.recentPaths))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Open note by name…", text: $model.query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .padding(14)
                    .background(palette.chrome)
                results
            }
            .background(palette.background)
            .navigationTitle("Quick Open")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    ActionButton(title: "Cancel") { finish(.nothing) }
                }
            }
        }
        .task {
            focused = true
            await loadCandidates()
        }
        .onChange(of: session.indexRevision) { Task { await loadCandidates() } }
    }

    private func loadCandidates() async {
        model.setCandidates(await session.quickOpenCandidates(viewedFiles: session.abilities.previewsFiles))
    }

    private var results: some View {
        List {
            if model.canCreate {
                Button(action: submit) {
                    Label("Create “\(model.trimmedQuery)”", icon: .add)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                Button {
                    model.select(index)
                    submit()
                } label: {
                    row(result)
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowBackground(RowBackground(selected: index == model.selectedIndex))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ result: QuickOpenResult) -> some View {
        HStack(spacing: 10) {
            AppIconView(session.noteIcon(.note, atPath: result.path)).foregroundStyle(palette.muted).iconColumn()
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: result.title).lineLimitForTextSize()
                Text(verbatim: detail(result)).font(.caption).foregroundStyle(palette.muted).lineLimitForTextSize()
            }
            Spacer(minLength: 0)
            if result.isRecent {
                AppIconView(.history, size: 14.5).foregroundStyle(palette.faint)
                    .accessibilityLabel(Text("Recently opened"))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func detail(_ result: QuickOpenResult) -> String {
        var parts: [String] = []
        if let alias = result.matchedAlias { parts.append(String(localized: "Alias: \(alias)")) }
        parts.append(result.folder.isEmpty ? String(localized: "Vault root") : result.folder)
        return parts.joined(separator: "  ·  ")
    }

    private func submit() {
        if let result = model.selected {
            if session.opensInViewer(result.path) {
                finish(.file(result.path))
            } else {
                session.openFromList(result.path, besideList: noteIsShown) { session.open(result.path) }
                finish(.note)
            }
        } else if model.canCreate {
            let title = model.trimmedQuery
            Task {
                let created = await session.createNote(named: title, text: "# \(title)\n")
                finish(created != nil ? .note : .nothing)
            }
        }
    }
}
