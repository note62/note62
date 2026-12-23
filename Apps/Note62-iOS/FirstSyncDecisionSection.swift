import SharedUI
import SwiftUI
import SyncKit
import UIKit

/// The question of the first synchronization (docs/06, "První synchronizace s poznámkami na obou stranách"): this
/// device and the server both hold notes, and nothing is transferred until the user chooses how to join them. Shown in
/// the sync sheet; replacing the server's notes deletes for every device and asks once more.
struct FirstSyncDecisionSection: View {
    let question: FirstSyncQuestion
    let service: SyncService
    @State private var confirmsOverwrite = false

    private let isPad = UIDevice.current.userInterfaceIdiom == .pad

    var body: some View {
        Section {
            count(isPad ? "Files on This iPad" : "Files on This iPhone", question.localFiles)
            count("Files on the Server", question.remoteFiles)
            // One button in each row: a row of a list with more of them would run all on one tap.
            choice(
                detail:
                    "Keep the notes of both sides. A note that differs on the two sides is merged or kept as a conflict copy."
            ) {
                ActionButton(title: "Merge") { decide(.merge) }
            }
            choice(
                detail: isPad
                    ? "Move the notes of this iPad to the vault trash and download the notes of the server."
                    : "Move the notes of this iPhone to the vault trash and download the notes of the server."
            ) {
                ActionButton(title: "Use the Server") { decide(.useServer) }
            }
            choice(
                detail: isPad
                    ? "Overwrite the server with the notes of this iPad. Notes only on the server are deleted for every device."
                    : "Overwrite the server with the notes of this iPhone. Notes only on the server are deleted for every device."
            ) {
                ActionButton(title: isPad ? "Use This iPad…" : "Use This iPhone…") { confirmsOverwrite = true }
                    // On the button: an iPad shows the dialog as a popover next to it.
                    .confirmationDialog(
                        "Replace the notes on the server?", isPresented: $confirmsOverwrite, titleVisibility: .visible
                    ) {
                        Button("Replace Notes on the Server", role: .destructive) { decide(.useThisMac) }
                    } message: {
                        Text(
                            isPad
                                // swiftlint:disable:next line_length
                                ? "Every device gets the notes of this iPad. Notes only on the server are deleted; other devices move them to their trash."
                                // swiftlint:disable:next line_length
                                : "Every device gets the notes of this iPhone. Notes only on the server are deleted; other devices move them to their trash."
                        )
                    }
            }
        }
        .disabled(service.isRunning)
    }

    private func decide(_ choice: FirstSyncMode) {
        Task { await service.decideFirstSync(choice) }
    }

    private func choice(detail: LocalizedStringKey, @ViewBuilder button: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            button()
            Text(detail)
                .font(.footnote)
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
