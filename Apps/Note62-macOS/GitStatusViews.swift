import AppKit
import GitKit
import SharedUI
import SwiftUI
import ThemeKit

extension EnvironmentValues {
    /// The Git state of the window's vault (`nil` in a view that has none, e.g. a preview).
    @Entry var gitState: GitStateModel?
}

extension GitFileState {
    /// The color of the mark in the tree.
    func markColor(_ states: StateColors) -> Color {
        switch self {
        case .modified: states.warning
        case .added: states.success
        case .deleted: .gray
        case .conflicted: states.danger
        }
    }

    var markDescription: Text {
        switch self {
        case .modified: Text("Modified in Git")
        case .added: Text("New in Git")
        case .deleted: Text("Deleted in Git")
        case .conflicted: Text("Conflict in Git")
        }
    }
}

/// What makes the Git state worth reading again: the tree or the index changed (a save, a pull, a checkout).
struct GitRefreshKey: Hashable {
    let links: Int
    let index: Int
}

/// Gives the window's views the Git state of its vault and keeps it fresh: passive, read off the main thread.
struct GitStateFollowing: ViewModifier {
    let session: VaultSession
    @State private var model = GitStateModel(access: GitAccessBookmarks())

    func body(content: Content) -> some View {
        content
            .environment(\.gitState, model)
            .task(id: session.vault.rootURL) {
                model.attach(vault: session.vault.rootURL)
                await model.refresh()
                // A commit or a checkout elsewhere touches only `.git`, which the watcher of the vault skips.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    await model.refresh()
                }
                model.detach()
            }
            .task(id: GitRefreshKey(links: session.linkRevision, index: session.indexRevision)) {
                // Files changed (a save, a pull): one read after a short pause, so a burst of changes is one read.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await model.refresh()
            }
    }
}

/// The small dot after a name in the tree: a changed, new or conflicting file, or a folder with such files in it.
struct GitMarkView: View {
    let state: GitFileState
    var isFolder = false
    @Environment(\.stateColors) private var states

    var body: some View {
        AppIconView(.circleFilled, size: 7)
            .foregroundStyle(state.markColor(states))
            .opacity(isFolder ? 0.6 : 1)
            .help(state.markDescription)
            .accessibilityLabel(state.markDescription)
    }
}

/// The branch and the summary of the repository in the status bar (docs/09), or the one-time request for access to
/// the folder above the vault that holds `.git`. Shown only for a vault in a repository.
struct GitStatusItem: View {
    let model: GitStateModel
    let fit: StatusBarFit

    var body: some View {
        switch model.availability {
        case .available:
            if let snapshot = model.snapshot, hasRoom(for: snapshot) { summary(snapshot) }
        case .needsAccess(let folder) where fit.shows(.gitBranch):
            StatusItemButton(
                help: "Note62 needs your permission to read the Git repository above this vault.",
                action: { Self.askForAccess(folder: folder, model: model) },
                label: {
                    HStack(spacing: 3) {
                        AppIconView(.gitBranch, size: 11.5)
                        Text("Allow Git Access…")
                    }
                })
        case .needsAccess, .unknown, .noRepository:
            EmptyView()
        }
    }

    private func hasRoom(for snapshot: GitStatusSnapshot) -> Bool {
        fit.shows(.gitBranch) || snapshot.counts.conflicted > 0 && fit.shows(.gitConflicts)
    }

    private func summary(_ snapshot: GitStatusSnapshot) -> some View {
        let counts = snapshot.counts
        return HStack(spacing: 4) {
            AppIconView(.gitBranch, size: 11.5)
            if fit.shows(.gitBranch) {
                WidthLimit(160) { Text(verbatim: snapshot.head.displayName).truncationMode(.middle) }
            }
            if counts.conflicted > 0 {
                Group {
                    if fit.shows(.gitConflictsText) {
                        Text("\(counts.conflicted) conflicts")
                    } else {
                        AppIconView(.alert, size: 11)
                        Text(verbatim: counts.conflicted.formatted())
                    }
                }
                .foregroundStyle(.stateDanger)
            }
            let changed = counts.total - counts.conflicted
            if changed > 0, fit.shows(.gitChanges) { Text("\(changed) changes") }
        }
        .help(Self.help(for: snapshot))
        .accessibilityElement(children: .combine)
    }

    /// The tooltip: the whole story of HEAD and the counts.
    static func help(for snapshot: GitStatusSnapshot) -> Text {
        let head =
            snapshot.head.isDetached
            ? String(localized: "Detached HEAD at \(snapshot.head.displayName)")
            : String(localized: "Branch \(snapshot.head.displayName)")
        let counts = snapshot.counts
        guard !counts.isClean else { return Text(verbatim: head + "\n" + String(localized: "No changes in Git")) }
        let detail = String(
            localized:
                "Modified: \(counts.modified), new: \(counts.added), deleted: \(counts.deleted), conflicts: \(counts.conflicted)"
        )
        return Text(verbatim: head + "\n" + detail)
    }

    /// Asks once for the folder of the repository (`NSOpenPanel` starts in the folder that holds `.git`). Refusing
    /// switches Git off for the vault, and nobody asks again.
    @MainActor private static func askForAccess(folder: URL, model: GitStateModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.message = String(
            localized:
                "Choose the folder of the Git repository that holds this vault. Note62 only reads it and never changes it."
        )
        panel.prompt = String(localized: "Allow")
        guard panel.runModal() == .OK, let chosen = panel.url else {
            model.declineAccess()
            return
        }
        Task { await model.grantAccess(folder: chosen) }
    }
}
