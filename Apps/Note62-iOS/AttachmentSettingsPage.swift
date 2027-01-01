import IndexKit
import SharedUI
import SwiftUI
import TasksKit

/// Settings › Attachments (#907), as on the Mac: the attachment folders in the list of folders (a setting of the
/// vault), the search in the text of attachments with the state of the reading, how an image or a PDF is inserted, and
/// whether a photo loses its location (a setting of the vault).
struct AttachmentSettingsPage: View {
    let session: VaultSession
    @AppStorage(AttachmentSearchPreference.key) private var searchesAttachments =
        AttachmentSearchPreference.isOnByDefault
    @AppStorage(AttachmentInsertPreference.defaultsKey) private var insertPreference =
        AttachmentInsertPreference.ask.rawValue

    var body: some View {
        CardForm {
            Section {
                Toggle(
                    "Show attachment folders in the tree",
                    isOn: Binding(
                        get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 }))
            } header: {
                Text("Display")
            } footer: {
                Text("Attachment folders touch hint")
            }
            Section {
                Toggle("Search the text of attachments", isOn: $searchesAttachments)
                if searchesAttachments {
                    AttachmentReadingRow(status: session.attachmentReading)
                    if session.attachmentReading == .done {
                        AttachmentStatisticsRows(session: session)
                    }
                }
            } header: {
                Text("Search in attachments")
            } footer: {
                Text("Search in attachments touch hint")
            }
            Section {
                Picker("When inserting a PDF or an image", selection: $insertPreference) {
                    Text("Ask").tag(AttachmentInsertPreference.ask.rawValue)
                    Text("Insert into page").tag(AttachmentInsertPreference.embed.rawValue)
                    Text("Insert as link").tag(AttachmentInsertPreference.link.rawValue)
                }
                .pickerStyle(.navigationLink)
            } header: {
                Text("Inserting")
            } footer: {
                Text("Insert mode touch hint")
            }
            Section {
                Toggle(
                    "Remove the location from photos",
                    isOn: Binding(get: { session.removesPhotoLocation }, set: { session.removesPhotoLocation = $0 }))
            } footer: {
                Text("Photo location hint")
            }
        }
        .settingsPage("Attachments")
    }
}

/// What the reading found, once it is done (#908).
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
                ProgressView()
                Text("Preparing the model…")
            case .reading(let done, let total):
                ProgressView()
                Text("Reading attachments \(CountText.number(done)) of \(CountText.number(total))")
            case .done:
                Text("Done")
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
