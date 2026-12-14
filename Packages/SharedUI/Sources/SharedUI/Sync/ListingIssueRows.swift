import SwiftUI
import SyncKit

/// The names on the server that the synchronization left out, group by group: what is wrong and what to do about it.
/// Shared by the sync popover of the Mac and the sync sheet of the iPhone; the words live in the app catalogs.
public struct ListingIssueRows: View {
    private let groups: [ListingIssueGroup]

    public init(groups: [ListingIssueGroup]) { self.groups = groups }

    public var body: some View {
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    HStack {
                        Text(Self.title(group.kind))
                        Spacer()
                        Text(group.count, format: .number).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: group.affectsSynchronization ? "exclamationmark.triangle" : "info.circle")
                }
                .fontWeight(.medium)
                .foregroundStyle(group.affectsSynchronization ? Color.orange : Color.secondary)
                Text(Self.explanation(group.kind))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ForEach(group.names, id: \.self) { name in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let partner = group.collisions[name] {
                            Text(Self.collisionNote(partner))
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                    }
                }
                if group.hiddenCount > 0 {
                    Text("and \(group.hiddenCount) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    static func title(_ kind: ListingIssueGroup.Kind) -> LocalizedStringKey {
        switch kind {
        case .nameNotNFC: "Names in another Unicode form on the server"
        case .duplicateName: "Names that collide on the server"
        case .unopenableName: "Files on the server that do not open"
        case .foreignName: "Other files on the server"
        }
    }

    static func collisionNote(_ partner: String) -> LocalizedStringKey {
        // swiftlint:disable:next line_length
        "Same name as the synchronized file \(partner) in another Unicode form, so only that file is synchronized. Rename one of the two on the server."
    }

    static func explanation(_ kind: ListingIssueGroup.Kind) -> LocalizedStringKey {
        switch kind {
        case .nameNotNFC:
            // swiftlint:disable:next line_length
            "The server stores these names in another Unicode form, so they are skipped and never overwritten. Rename or remove them on the server."
        case .duplicateName:
            // swiftlint:disable:next line_length
            "These names become the same one after normalization; only the first is synchronized. Rename or remove the others on the server."
        case .unopenableName:
            // swiftlint:disable:next line_length
            "Their names look like those of this encrypted vault but do not open (a proxy may have changed their letter case). Nothing is deleted from this vault until this is fixed."
        case .foreignName:
            // swiftlint:disable:next line_length
            "They do not belong to this encrypted vault (for example a file put there by another program). They are not synchronized and not changed."
        }
    }
}
