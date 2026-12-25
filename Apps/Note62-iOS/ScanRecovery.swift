import SharedUI
import SwiftUI

/// Saves the scans that were left without an answer where they go, by an earlier run or a vault that could not be
/// written, and says where (docs/05).
struct ScanRecoveryModifier: ViewModifier {
    let session: VaultSession
    @State private var recovered: String?

    func body(content: Content) -> some View {
        content
            .task(id: ObjectIdentifier(session)) {
                let support =
                    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                let notes = await ScanDrafts(applicationSupport: support, vaultID: session.vault.id)
                    .recover(into: session, name: String(localized: "Scan"))
                if !notes.isEmpty { recovered = notes.joined(separator: "\n") }
            }
            .alert(
                "An unfinished scan was saved",
                isPresented: Binding(get: { recovered != nil }, set: { if !$0 { recovered = nil } }),
                presenting: recovered
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { notes in
                Text("Saved to \(notes)")
            }
    }
}
