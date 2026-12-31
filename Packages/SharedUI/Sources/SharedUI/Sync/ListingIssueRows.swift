import IconKit
import IconKitUI
import SwiftUI
import SyncKit

/// The names on the server that the synchronization left out, group by group: what is wrong and what to do about it.
/// Shared by the sync popover of the Mac and the sync sheet of the iPhone; the words live in the app catalogs.
public struct ListingIssueRows: View {
    private let groups: [ListingIssueGroup]
    private let service: SyncService?
    @State private var replacing: String?
    @State private var problem: ListingRepairProblem?

    /// With a `service`, a name in another Unicode form can be replaced with the local file (after a confirmation).
    public init(groups: [ListingIssueGroup], service: SyncService? = nil) {
        self.groups = groups
        self.service = service
    }

    public var body: some View {
        rows
            .confirmationDialog(
                "Replace the version on the server with the local one?", isPresented: asksToReplace,
                titleVisibility: .visible
            ) {
                Button("Replace the Server Copy", role: .destructive) {
                    if let name = replacing { replace(name) }
                }
                Button("Cancel", role: .cancel) { replacing = nil }
            } message: {
                if let name = replacing {
                    Text(
                        // swiftlint:disable:next line_length
                        "The file \(name) is deleted from the server and the version in this vault is uploaded under the same name. The copy on the server cannot be restored."
                    )
                }
            }
    }

    private var asksToReplace: Binding<Bool> {
        Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })
    }

    private func replace(_ name: String) {
        guard let service else { return }
        replacing = nil
        problem = nil
        Task {
            do { try await service.replaceRemoteVersion(named: name) } catch {
                problem = error as? ListingRepairProblem ?? .failed((error as NSError).localizedDescription)
            }
        }
    }

    private func repairNote(_ problem: ListingRepairProblem) -> Text {
        switch problem {
        case .notRepairable: Text("This name is not on the server any more, or it cannot be replaced.")
        case .noLocalFile:
            Text(
                // swiftlint:disable:next line_length
                "There is no file of this name in this vault, so the copy on the server is the only one and is not deleted. Rename it on the server."
            )
        case .synchronizationOff: Text("Turn the synchronization on first.")
        case .failed(let detail): Text("The server refused the change: \(detail)")
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    HStack {
                        Text(Self.title(group.kind))
                        Spacer()
                        Text(group.count, format: .number).foregroundStyle(.secondary)
                    }
                } icon: {
                    AppIconView(group.affectsSynchronization ? .alert : .info)
                }
                .fontWeight(.medium)
                .foregroundStyle(
                    group.affectsSynchronization ? AnyShapeStyle(.stateWarning) : AnyShapeStyle(.secondary))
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
                                .foregroundStyle(.stateWarning)
                                .textSelection(.enabled)
                        }
                        if let service, service.canReplaceRemoteVersion(named: name) {
                            Button("Replace the Server Copy…") { replacing = name }
                                .font(.caption)
                        }
                    }
                }
                if let problem, group.kind == .nameNotNFC {
                    repairNote(problem).font(.caption).foregroundStyle(.stateWarning)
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
