import SwiftUI

/// The strip over the card of a file from outside the vault (docs/09): says where the file is and offers the copy
/// into the vault.
public struct ExternalFileStrip: View {
    let session: VaultSession
    let card: ExternalFileCard
    let palette: ThemePalette
    @State private var copying = false

    public init(session: VaultSession, card: ExternalFileCard, palette: ThemePalette) {
        self.session = session
        self.card = card
        self.palette = palette
    }

    public var body: some View {
        NoticeStrip(
            tone: .info, message: "The file is not in the vault",
            detail: Text(card.url.path(percentEncoded: false)),
            actions: card.isCopying
                ? []
                : [
                    NoticeStrip.Action(title: "Copy to Inbox") {
                        Task {
                            if case .failure(let failure) = await session.copyExternalFileToInbox() {
                                card.copyFailure = failure
                            }
                        }
                    },
                    NoticeStrip.Action(title: "Copy to…") { copying = true },
                    NoticeStrip.Action(title: "Close") { session.closeExternalFile() },
                ],
            palette: palette
        )
        .sheet(isPresented: $copying) {
            ExternalCopySheet(session: session, card: card) { copying = false }
        }
    }
}
