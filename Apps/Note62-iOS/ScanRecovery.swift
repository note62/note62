import SharedUI
import SwiftUI

extension CaptureDrafts {
    /// Where this device keeps the photos that could not be written into the vault of `session`.
    @MainActor static func ofDevice(_ session: VaultSession) -> CaptureDrafts {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return CaptureDrafts(applicationSupport: support, vaultID: session.vault.id)
    }
}

/// Saves the scans that were left without an answer where they go, by an earlier run or a vault that could not be
/// written, and the photos that could not be written, and says where (docs/05).
struct ScanRecoveryModifier: ViewModifier {
    /// Again when it is known which folders are protected.
    private struct Attempt: Hashable {
        let session: ObjectIdentifier
        let isProtectionUnclear: Bool
    }

    let session: VaultSession
    @State private var recovered: String?

    func body(content: Content) -> some View {
        content
            .task(id: Attempt(session: ObjectIdentifier(session), isProtectionUnclear: session.isProtectionUnclear)) {
                let support =
                    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                var notes = await ScanDrafts(applicationSupport: support, vaultID: session.vault.id)
                    .recover(into: session, name: String(localized: "Scan"))
                notes += await CaptureDrafts.ofDevice(session).recover(into: session, name: String(localized: "Photo"))
                if !notes.isEmpty { recovered = notes.joined(separator: "\n") }
            }
            .alert(
                "A scan or a photo that waited was saved",
                isPresented: Binding(get: { recovered != nil }, set: { if !$0 { recovered = nil } }),
                presenting: recovered
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { notes in
                Text("Saved to \(notes)")
            }
    }
}
