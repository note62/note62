import SharedUI
import SwiftUI
import TasksKit

/// Settings › Attachments (#907): the attachment folders in the tree (a setting of the vault) and the search in the
/// text of attachments (a setting of the app), with the state of the reading. The reading is not in the status bar.
struct AttachmentSettingsView: View {
    @Environment(ActiveSync.self) private var active
    @AppStorage(SearchSettings.attachmentsKey) private var searchesAttachments = true

    var body: some View {
        SettingsForm {
            Section {
                if let session = active.session {
                    Toggle(
                        "Show attachment folders in the tree",
                        isOn: Binding(
                            get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 })
                    )
                    .id(session.vault.id)
                } else {
                    Text("Open a vault to set its attachment folders.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Display")
            } footer: {
                if active.session != nil { Text("Attachment folders hint") }
            }
            Section {
                Toggle("Search the text of attachments", isOn: $searchesAttachments)
                if searchesAttachments, let session = active.session {
                    AttachmentReadingRow(status: session.attachmentReading)
                }
            } header: {
                Text("Search in attachments")
            } footer: {
                Text("Search in attachments hint")
            }
        }
        .padding(.vertical, 4)
    }
}

/// The state of the reading: the model being prepared, the count of the attachments read, or done.
private struct AttachmentReadingRow: View {
    let status: AttachmentReadingStatus

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .off:
                EmptyView()
            case .preparingModel:
                ProgressView().controlSize(.small)
                Text("Preparing the model…")
            case .reading(let done, let total):
                ProgressView().controlSize(.small)
                Text("Reading attachments \(CountText.number(done)) of \(CountText.number(total))")
            case .done:
                Text("Done")
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
