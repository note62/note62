import SwiftUI

/// The strip that tells, once per vault, that the synchronization of Note62 and Git may change the same files
/// (docs/06). It also looks whether it is due: when the vault opens and when the synchronization is switched on.
public struct GitSyncNoticeStrip: View {
    let session: VaultSession
    let palette: ThemePalette

    public init(session: VaultSession, palette: ThemePalette) {
        self.session = session
        self.palette = palette
    }

    private var syncEnabled: Bool { session.sync?.isEnabled == true }

    public var body: some View {
        VStack(spacing: 0) {
            if session.gitSyncNotice.isShown {
                NoticeStrip(
                    tone: .info, message: "This vault is in a Git repository",
                    detail: Text(
                        """
                        Synchronization in Note62 and Git can change the same files, so check what changed before \
                        you commit or pull. The .git folder is not synchronized.
                        """),
                    actions: [NoticeStrip.Action(title: "OK") { session.gitSyncNotice.dismiss() }],
                    palette: palette)
            }
        }
        .task(id: syncEnabled) { await session.gitSyncNotice.evaluate(syncEnabled: syncEnabled) }
    }
}
