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

    var body: some View {
        Group {
            if notePath == nil {
                ContentUnavailableView(
                    "No note selected",
                    systemImage: "doc.text",
                    description: Text("Pick a note in the sidebar."))
            } else if session.indexState == .building && !loaded {
                ProgressView("Indexing…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.index == nil {
                ContentUnavailableView(
                    "Backlinks are not available",
                    systemImage: "link",
                    description: Text("The index of the vault is not ready."))
            } else if let path = notePath, session.root.item(at: path)?.isLocked == true {
                ContentUnavailableView(
                    "Locked note",
                    systemImage: "lock",
                    description: Text("The index does not know the links of locked notes."))
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        List {
            Section("Linked Mentions") {
                if result.linked.isEmpty {
                    Text("No note links here yet.").foregroundStyle(.secondary)
                }
                ForEach(result.linked) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        Button {
                            session.open(group.path, line: group.mentions.first?.line)
                        } label: {
                            Label(group.title, systemImage: "doc.text").fontWeight(.medium).lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        ForEach(group.mentions) { mention in
                            Button {
                                session.open(group.path, line: mention.line)
                            } label: {
                                Text(mention.text)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .contain)
                }
            }
            Section("Unlinked Mentions") {
                if result.unlinked.isEmpty {
                    Text("No other note mentions the name.").foregroundStyle(.secondary)
                }
                ForEach(result.unlinked) { mention in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Button {
                                session.open(mention.path, line: mention.line)
                            } label: {
                                Label(mention.title, systemImage: "doc.text").fontWeight(.medium).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Button("Link") { link(mention) }
                                .controlSize(.small)
                                .accessibilityLabel(Text("Link the mention in \(mention.title)"))
                        }
                        Text(mention.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func link(_ mention: UnlinkedMention) {
        guard let path = notePath else { return }
        Task {
            await session.link(mention, to: path)
            await reload()
        }
    }
}
