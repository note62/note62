import AppKit
import IndexKit
import SharedUI
import SwiftUI
import TasksKit

private let listHeight: CGFloat = 340

/// ⌘O: fuzzy search in the names, aliases and paths of the notes. Enter opens, with no match it creates a note.
struct QuickOpenView: View {
    let session: VaultSession
    let onClose: () -> Void
    @State private var model: QuickOpenModel

    init(session: VaultSession, initialQuery: String = "", onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
        let model = QuickOpenModel(recents: session.recentPaths)
        model.query = initialQuery
        _model = State(initialValue: model)
    }

    var body: some View {
        PalettePanel(
            prompt: "Open note by name…", symbol: .search, query: $model.query,
            onMove: { model.moveSelection(by: $0) }, onSubmit: { submit() },
            onSubmitAlternate: { submit(inNewTab: true) }, onClose: close,
            content: { results },
            footer: { Text("↩ Open   ⌘↩ Open in New Tab   ↑↓ Choose   esc Close") }
        )
        .task { await reload() }
        .onChange(of: session.indexRevision) { Task { await reload() } }
        .onChange(of: session.root) { Task { await reload() } }
    }

    @ViewBuilder private var results: some View {
        if model.canCreate {
            PaletteMessage(
                text: "No note matches. Press Return to create “\(model.trimmedQuery)”.", symbol: .add)
        } else if model.results.isEmpty {
            PaletteMessage(text: "This vault has no notes yet.", symbol: .inbox)
        } else {
            PaletteList(
                count: model.results.count, selected: model.selectedIndex,
                height: min(listHeight, CGFloat(model.results.count) * 46 + 12),
                onSelect: { index in
                    model.select(index)
                    submit(inNewTab: NSEvent.modifierFlags.contains(.option))
                },
                row: { index in
                    let result = model.results[index]
                    QuickOpenRow(result: result, icon: session.noteIcon(.note, atPath: result.path))
                })
        }
    }

    private func reload() async {
        model.setCandidates(await session.quickOpenCandidates())
    }

    private func submit(inNewTab: Bool = false) {
        if let result = model.selected {
            close()
            session.open(result.path, inNewTab: inNewTab)
        } else if model.canCreate {
            let title = model.trimmedQuery
            close()
            Task { await session.createNote(named: title, text: "# \(title)\n") }
        }
    }

    private func close() {
        onClose()
        EditorFocus.restore()
    }
}

private struct QuickOpenRow: View {
    let result: QuickOpenResult
    let icon: AppIcon

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if result.isRecent {
                AppIconView(.history, size: 14.5)
                    .foregroundStyle(.tertiary)
                    .help("Recently opened")
                    .accessibilityLabel("Recently opened")
            }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let alias = result.matchedAlias { parts.append(String(localized: "Alias: \(alias)")) }
        parts.append(result.folder.isEmpty ? String(localized: "Vault root") : result.folder)
        return parts.joined(separator: "  ·  ")
    }
}

/// ⌘K: search in the vault. The full text and, where the device has a model, the meaning of the notes are one list;
/// the switch in the footer limits it to one of them. The result opens at the line of the first match.
struct VaultSearchView: View {
    let session: VaultSession
    let onClose: () -> Void
    @State private var model: VaultSearchModel

    init(session: VaultSession, initialQuery: String = "", onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
        let model = VaultSearchModel(session: session)
        model.query = initialQuery
        _model = State(initialValue: model)
    }

    var body: some View {
        PalettePanel(
            prompt: "Search in the vault…", symbol: .textSearch, query: $model.query,
            onMove: { model.moveSelection(by: $0) }, onSubmit: { submit() }, onClose: close,
            content: { results },
            footer: { footer }
        )
        .onChange(of: session.indexRevision) { model.refresh() }
        .onChange(of: session.searchRevision) { model.refresh() }
        // The model was switched off in Settings while the search is open: "By meaning" has nothing to run on.
        .onChange(of: session.embedder == nil) { model.resetRankingIfUnavailable() }
    }

    @ViewBuilder private var results: some View {
        switch model.phase {
        case .idle:
            PaletteMessage(
                text: "Type to search the text of all notes.\nOperators: tag:name  path:folder  \"exact phrase\"")
        case .searching:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 90)
        case .noResults where session.isIndexing:
            PaletteMessage(text: indexingText, symbol: .sync)
        case .noResults:
            PaletteMessage(text: "No results.", symbol: .search)
        case .unavailable:
            PaletteMessage(text: "The search index is not available.", symbol: .alert)
        case .failed where session.isIndexing:
            PaletteMessage(text: indexingText, symbol: .sync)
        case .failed(let message):
            PaletteMessage(text: "The search failed: \(message)", symbol: .alert)
        case .results:
            PaletteList(
                count: model.results.count, selected: model.selectedIndex, height: listHeight,
                onSelect: { index in
                    model.select(index)
                    submit(inNewTab: NSEvent.modifierFlags.contains(.option))
                },
                row: { index in SearchResultRow(result: model.results[index]) })
        }
    }

    /// The progress of the indexing the search results wait for ("Indexing… (3 of 12)").
    private var indexingFooter: LocalizedStringKey {
        guard let progress = session.indexProgress, progress.total > 0 else { return "Indexing…" }
        return "Indexing… (\(CountText.number(progress.processed)) of \(CountText.number(progress.total)))"
    }

    private var indexingText: LocalizedStringKey {
        guard let progress = session.indexProgress, progress.total > 0 else {
            return "Indexing… Results appear as the notes are indexed."
        }
        let done = CountText.number(progress.processed)
        return "Indexing… (\(done) of \(CountText.number(progress.total))) Results appear as the notes are indexed."
    }

    private var footer: some View {
        HStack {
            Text("↩ Open at the match   ↑↓ Choose   esc Close")
            Spacer()
            if session.embedder != nil {
                AppSegmentedControl(
                    options: [
                        (SearchMode.hybrid, Text("Combined")), (.exact, Text("Exact")),
                        (.semantic, Text("By meaning")),
                    ], selection: $model.ranking
                )
                .controlSize(.small)
            }
            if session.isIndexing {
                Label(indexingFooter, icon: .sync)
            } else if session.searchPreparation != nil {
                Label("Indexing meaning and attachments…", icon: .sync)
            } else if case .failed = session.indexState {
                Label("The search index is not available.", icon: .alert)
            }
        }
    }

    private func submit(inNewTab: Bool = false) {
        guard let result = model.selected else { return }
        close()
        Task { await model.open(result, inNewTab: inNewTab) }
    }

    private func close() {
        onClose()
        EditorFocus.restore()
    }
}

private struct SearchResultRow: View {
    let result: SearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(result.title).fontWeight(.medium).lineLimit(1)
                if !result.folder.isEmpty {
                    Text(result.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if !result.snippet.isEmpty {
                Text(result.attributedSnippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let name = result.attachmentName {
                Label(name, icon: .attachment)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// ⇧⌘P: all commands of the app that can run now, with their shortcuts.
struct CommandPaletteView: View {
    let onClose: () -> Void
    @State private var model: CommandPaletteModel

    init(commands: [PaletteCommand], initialQuery: String = "", onClose: @escaping () -> Void) {
        self.onClose = onClose
        let model = CommandPaletteModel(
            commands: commands,
            recent: UserDefaults.standard.stringArray(forKey: "palette.recent") ?? [],
            didChangeRecent: { UserDefaults.standard.set($0, forKey: "palette.recent") })
        model.query = initialQuery
        _model = State(initialValue: model)
    }

    var body: some View {
        PalettePanel(
            prompt: "Type a command…", symbol: .command, query: $model.query,
            onMove: { model.moveSelection(by: $0) }, onSubmit: submit, onClose: close,
            content: { results },
            footer: { Text("↩ Run   ↑↓ Choose   esc Close") }
        )
    }

    @ViewBuilder private var results: some View {
        if model.results.isEmpty {
            PaletteMessage(text: "No command matches.", symbol: .command)
        } else {
            PaletteList(
                count: model.results.count, selected: model.selectedIndex,
                height: min(listHeight, CGFloat(model.results.count) * 34 + 12),
                onSelect: { index in
                    model.select(index)
                    submit()
                },
                row: { index in
                    HStack {
                        Text(model.results[index].title).lineLimit(1)
                        Spacer(minLength: 12)
                        if let shortcut = model.results[index].shortcut {
                            Text(shortcut).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                })
        }
    }

    private func submit() {
        guard let command = model.runSelected() else { return }
        close()
        // The panel is gone first, so the command acts on the window under it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            command.perform()
        }
    }

    private func close() {
        onClose()
        EditorFocus.restore()
    }
}
