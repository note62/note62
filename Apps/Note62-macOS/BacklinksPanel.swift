import LockKit
import SharedUI
import SwiftUI
import VaultKit

/// Backlinks of the open note (docs/09): the notes that link to it with the lines, and the notes that only
/// mention its name, with a button that turns the mention into a link.
struct BacklinksPanel: View {
    let session: VaultSession
    @State private var result = BacklinksResult()
    @State private var loaded = false

    private var notePath: String? { session.openNotePath }

    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Backlinks") {
                if !result.linked.isEmpty {
                    Text(verbatim: String(result.linked.count)).chromeFont(11).foregroundStyle(chrome.muted)
                }
            }
            Group {
                if notePath == nil {
                    PanelEmpty(symbol: "doc.text", title: "No note selected", text: "Pick a note in the sidebar.")
                } else if session.indexState == .building && !loaded {
                    ProgressView("Indexing…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.index == nil {
                    PanelEmpty(
                        symbol: "link", title: "Backlinks are not available",
                        text: "The index of the vault is not ready.")
                } else if let path = notePath, session.root.item(at: path)?.isLocked == true {
                    PanelEmpty(
                        symbol: "lock", title: "Locked note",
                        text: "The index does not know the links of locked notes.")
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: Reload(path: notePath, revision: session.indexRevision, ready: session.index != nil)) {
            await reload()
        }
    }

    private struct Reload: Hashable {
        let path: String?
        let revision: Int
        let ready: Bool
    }

    private func reload() async {
        guard let path = notePath else {
            result = BacklinksResult()
            return
        }
        let fresh = await session.backlinks(for: path)
        guard !Task.isCancelled else { return }
        result = fresh
        loaded = true
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PanelSectionTitle(title: "Linked Mentions", count: result.linked.count)
                if result.linked.isEmpty {
                    Text("No note links here yet.").chromeFont(12).foregroundStyle(chrome.muted)
                        .padding(.horizontal, 14).padding(.vertical, 4)
                }
                ForEach(result.linked) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            session.open(group.path, line: group.mentions.first?.line)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(chrome.muted)
                                Text(group.title).lineLimit(1)
                            }
                            .chromeFont(12.5, .medium)
                            .foregroundStyle(chrome.text)
                            .frame(minHeight: 24, alignment: .leading)
                            .panelRow()
                        }
                        .buttonStyle(.plain)
                        ForEach(group.mentions) { mention in
                            Button {
                                session.open(group.path, line: mention.line)
                            } label: {
                                Text(mention.text)
                                    .chromeFont(11.5)
                                    .foregroundStyle(chrome.muted)
                                    .lineLimit(2)
                                    .padding(.leading, 17)
                                    .padding(.vertical, 2)
                                    .panelRow()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 4)
                    .accessibilityElement(children: .contain)
                }
                PanelSectionTitle(title: "Unlinked Mentions", count: result.unlinked.count)
                if result.unlinked.isEmpty {
                    Text("No other note mentions the name.").chromeFont(12).foregroundStyle(chrome.muted)
                        .padding(.horizontal, 14).padding(.vertical, 4)
                }
                ForEach(result.unlinked) { mention in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Button {
                                session.open(mention.path, line: mention.line)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(chrome.muted)
                                    Text(mention.title).lineLimit(1)
                                }
                                .chromeFont(12.5, .medium)
                                .foregroundStyle(chrome.text)
                            }
                            .buttonStyle(.plain)
                            Spacer(minLength: 0)
                            Button("Link") { link(mention) }
                                .controlSize(.small)
                                .accessibilityLabel(Text("Link the mention in \(mention.title)"))
                        }
                        Text(mention.text).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(2)
                            .padding(.leading, 17)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 3)
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func link(_ mention: UnlinkedMention) {
        guard let path = notePath else { return }
        Task {
            await session.link(mention, to: path)
            await reload()
        }
    }
}
