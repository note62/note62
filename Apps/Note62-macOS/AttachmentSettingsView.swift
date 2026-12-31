import IndexKit
import SharedUI
import SwiftUI
import TasksKit

/// Settings › Attachments (#907): the attachment folders in the tree (a setting of the vault) and the search in the
/// text of attachments (a setting of the app), with the state of the reading. The reading is not in the status bar.
struct AttachmentSettingsView: View {
    @Environment(ActiveSync.self) private var active
    @AppStorage(SearchSettings.attachmentsKey) private var searchesAttachments = true
    @AppStorage(AttachmentInsertPreference.defaultsKey) private var insertPreference =
        AttachmentInsertPreference.ask.rawValue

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
                    if session.attachmentReading == .done {
                        // Another vault gets its own rows: the state of the old ones must not outlive its session.
                        AttachmentStatisticsRows(session: session).id(session.vault.id)
                    }
                }
            } header: {
                Text("Search in attachments")
            } footer: {
                Text("Search in attachments hint")
            }
            Section {
                LabeledContent("When inserting a PDF or an image") {
                    AppPopup(
                        options: [
                            (AttachmentInsertPreference.ask.rawValue, Text("Ask")),
                            (AttachmentInsertPreference.embed.rawValue, Text("Insert into page")),
                            (AttachmentInsertPreference.link.rawValue, Text("Insert as link")),
                        ],
                        selection: $insertPreference)
                }
            } header: {
                Text("Inserting")
            } footer: {
                Text("Insert mode hint")
            }
            if let session = active.session {
                Section {
                    Toggle(
                        "Remove the location from photos",
                        isOn: Binding(get: { session.removesPhotoLocation }, set: { session.removesPhotoLocation = $0 })
                    )
                    .id(session.vault.id)
                } footer: {
                    Text("Photo location hint")
                }
            }
        }
        .safeAreaPadding(.vertical, 4)
    }
}

/// What the reading found, once it is done (#908): files by kind, the words read, the files left out and when it ran.
private struct AttachmentStatisticsRows: View {
    let session: VaultSession
    @State private var statistics: VaultIndex.AttachmentStatistics?

    var body: some View {
        Group {
            if let statistics {
                row("PDFs with text", statistics.pdfsWithText)
                row("Scanned PDFs", statistics.scannedPDFs)
                row("Images read", statistics.images)
                row("Words read", statistics.words)
                if statistics.tooLarge > 0 { row("Skipped: too large", statistics.tooLarge) }
                if statistics.failed > 0 { row("Skipped: error or timed out", statistics.failed) }
                if let lastRun = statistics.lastRun {
                    LabeledContent("Last run") {
                        Text(lastRun, format: .dateTime.day().month().year().hour().minute())
                    }
                }
            }
        }
        .task(id: [session.indexRevision, session.searchRevision]) { statistics = await session.attachmentStatistics() }
    }

    private func row(_ title: LocalizedStringKey, _ value: Int) -> some View {
        LabeledContent(title) { Text(CountText.number(value)) }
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
