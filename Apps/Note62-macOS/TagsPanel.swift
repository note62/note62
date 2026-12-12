import MarkdownKit
import SharedUI
import SwiftUI

/// The Tags tab (docs/09): the tags of the open note and the tags of the vault with the number of notes. A click
/// on a tag searches the vault for the notes with it; the context menu shows its open tasks.
struct TagsPanel: View {
    let session: VaultSession
    let openTag: (String) -> Void
    @State private var noteTags: [String] = []
    @State private var vaultTags: [VaultTag] = []
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Tags")
            if noteTags.isEmpty && vaultTags.isEmpty {
                PanelEmpty(
                    symbol: "tag", title: "No tags",
                    text: "Tags of the note and of the vault, like #garden, show up here.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if session.openNote != nil, !session.showsNonNote {
                            PanelSectionTitle(title: "In This Note", count: noteTags.count)
                            if noteTags.isEmpty {
                                Text("This note has no tags.").chromeFont(12).foregroundStyle(chrome.muted)
                                    .padding(.horizontal, 14).padding(.vertical, 4)
                            }
                            ForEach(noteTags, id: \.self) { name in row(name, count: count(of: name)) }
                        }
                        PanelSectionTitle(title: "In the Vault", count: vaultTags.count)
                        ForEach(vaultTags) { tag in row(tag.name, count: tag.noteCount) }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.indexRevision) { vaultTags = await session.vaultTags() }
        .task(id: session.showsNonNote ? nil : session.openNote?.text) {
            guard !session.showsNonNote, let text = session.openNote?.text else {
                noteTags = []
                return
            }
            // Typing does not read the tags on every key.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            noteTags = await Task.detached(priority: .utility) { Self.tags(in: text) }.value
        }
    }

    private func count(of name: String) -> Int? {
        vaultTags.first { $0.name.lowercased() == name.lowercased() }?.noteCount
    }

    private func row(_ name: String, count: Int?) -> some View {
        Button {
            openTag(name)
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: "#\(name)").lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text(verbatim: String(count)).chromeFont(11.5).foregroundStyle(chrome.muted).monospacedDigit()
                }
            }
            .chromeFont(12.5)
            .foregroundStyle(chrome.text)
            .frame(minHeight: 24)
            .panelRow()
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Search Notes with the Tag") { openTag(name) }
            Button("Show Tasks with the Tag") { session.showTaskView(.tag(name)) }
        }
        .accessibilityLabel(Text(verbatim: "#\(name)"))
    }

    /// The tags of a note: those in the frontmatter and those in the text, each once, in the order of the note.
    nonisolated static func tags(in text: String) -> [String] {
        let document = MarkdownDocument(text)
        var seen = Set<String>()
        var result: [String] = []
        for name in (document.frontmatter?.tags ?? []) + document.tags.map(\.name)
        where seen.insert(name.lowercased()).inserted {
            result.append(name)
        }
        return result
    }
}
