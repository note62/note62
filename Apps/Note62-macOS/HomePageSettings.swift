import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// What kind of home page the popup offers (the note itself is chosen in a sheet).
private enum HomePageKind: Hashable {
    case none
    case dailyNote
    case note
}

/// Settings › Home Page: what a window of the vault shows when the vault is opened and when its last tab
/// is closed (docs/09).
struct HomePageSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var choosingNote = false
    @State private var failure: String?

    private var kind: Binding<HomePageKind> {
        Binding(
            get: {
                switch session.homePage {
                case .none: .none
                case .dailyNote: .dailyNote
                case .note: .note
                }
            },
            set: { choice in
                switch choice {
                case .none: write(.none)
                case .dailyNote: write(.dailyNote)
                case .note: choosingNote = true
                }
            })
    }

    var body: some View {
        Section {
            LabeledContent("Home Page") {
                AppPopup(
                    options: [
                        (HomePageKind.none, Text("homePage.none").italic()),
                        (HomePageKind.dailyNote, Text("Today’s Daily Note")),
                        (HomePageKind.note, Text("Note…")),
                    ], selection: kind)
            }
            if case .note(let path) = session.homePage {
                LabeledContent("Note") {
                    Button(VaultPath.name(of: path)) { choosingNote = true }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                if session.homePageIsMissing {
                    Text("The home page note is gone, so no home page is shown. Choose another note or None.")
                        .foregroundStyle(chrome.dangerText)
                }
            }
            if let failure {
                Text(failure).foregroundStyle(chrome.dangerText)
            }
        } footer: {
            Text("Home page hint")
        }
        .sheet(isPresented: $choosingNote) {
            HomePageNoteSheet(session: session) { write(.note($0)) }
        }
    }

    private func write(_ page: HomePage) {
        failure = session.setHomePage(page) ? nil : String(localized: "The home page could not be saved.")
    }
}

/// The choice of a note of the vault (the home page, the quick note): a search in the notes.
struct HomePageNoteSheet: View {
    var title: LocalizedStringKey = "Choose Home Page Note"
    /// Only Markdown notes are offered (the quick note), not editable attachments.
    var notesOnly = false
    let session: VaultSession
    let choose: (String) -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss
    @State private var model = QuickOpenModel()
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).chromeFont(14, .semibold)
            TextField("Search notes", text: $model.query, prompt: Text(verbatim: ""))
                .modifier(QueryFieldStyle(width: 360))
                .onSubmit { accept(chosen) }
            List(model.results, selection: $selection) { result in
                VStack(alignment: .leading, spacing: 0) {
                    Text(result.title).lineLimit(1)
                    if !result.folder.isEmpty {
                        Text(result.folder).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
                    }
                }
                .tag(result.path)
            }
            .frame(width: 360, height: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Choose") { accept(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(chosen == nil)
            }
        }
        .padding(20)
        .background(chrome.chrome)
        .task {
            model.setCandidates(await (notesOnly ? session.quickNoteCandidates() : session.quickOpenCandidates()))
        }
    }

    /// The note Return and Choose both take: the highlighted row while the results still list it, else the first
    /// result of the search.
    private var chosen: String? {
        if let selection, model.results.contains(where: { $0.path == selection }) { return selection }
        return model.selected?.path
    }

    private func accept(_ path: String?) {
        guard let path else { return }
        choose(path)
        dismiss()
    }
}
