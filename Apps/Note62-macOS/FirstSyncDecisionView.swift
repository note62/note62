import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The question of the first synchronization (docs/06, "První synchronizace s poznámkami na obou stranách"): this Mac
/// and the server both hold notes, and nothing is transferred until the user chooses how to join them. Shown in the
/// sync popover; "Use This Mac" deletes on the server for every device and asks once more.
struct FirstSyncDecisionRows: View {
    let question: FirstSyncQuestion
    let service: SyncService
    @State private var confirmsOverwrite = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                count("Files on This Mac", question.localFiles)
                count("Files on the Server", question.remoteFiles)
            }
            choice(
                "Merge",
                detail:
                    "Keep the notes of both sides. A note that differs on the two sides is merged or kept as a conflict copy."
            ) {
                decide(.merge)
            }
            choice(
                "Use the Server",
                detail: "Move the notes of this Mac to the vault trash and download the notes of the server."
            ) {
                decide(.useServer)
            }
            choice(
                "Use This Mac…",
                detail:
                    "Overwrite the server with the notes of this Mac. Notes only on the server are deleted for every device."
            ) {
                confirmsOverwrite = true
            }
        }
        .disabled(service.isRunning)
        .confirmationDialog("Replace the notes on the server?", isPresented: $confirmsOverwrite) {
            Button("Replace Notes on the Server", role: .destructive) { decide(.useThisMac) }
        } message: {
            Text(
                "Every device gets the notes of this Mac. Notes only on the server are deleted; other devices move them to their trash."
            )
        }
    }

    private func decide(_ choice: FirstSyncMode) {
        Task { await service.decideFirstSync(choice) }
    }

    private func choice(
        _ title: LocalizedStringKey, detail: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(title, action: action)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func count(_ label: LocalizedStringKey, _ value: Int) -> some View {
        LabeledContent {
            Text(value, format: .number)
        } label: {
            Text(label).foregroundStyle(.secondary)
        }
    }
}
