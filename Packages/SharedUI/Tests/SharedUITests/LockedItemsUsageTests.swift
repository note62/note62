import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Every way a note can link `attachments/pic.png` that the protection of attachments knows (raw HTML `<img src>` is
/// not one of them: the app does not take it for a link to a file of the vault).
let attachmentLinkKinds: [String] = [
    "![a](attachments/pic.png)\n",
    "![shared](\nattachments/pic.png)\n",
    "![shared][p]\n\n[p]: attachments/pic.png\n",
    "![[pic.png]]\n",
    "[[attachments/pic.png]]\n",
    "[file](attachments/pic.png)\n",
]

/// Who uses an attachment is read with the one complete reading of links (docs/16): every kind of link of another note,
/// readable or locked, keeps the attachment of a moved or trashed locked note where it is.
extension LockedItemsRefactorTests {
    /// `fixture()`: the locked `Inbox/Secret.md` links `pic.png`; `other` is another note of the folder that links it too.
    private func usageFixture(other: String, locked: Bool) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await fixture()
        if locked {
            let key = try session.locks.publicKey()
            try folder.writeBytes("Inbox/Other.md.n62lock", Array(try LockedFile.encrypt(Data(other.utf8), to: key)))
        } else {
            try folder.write("Inbox/Other.md", other)
        }
        await session.reload()
        return (folder, session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: attachmentLinkKinds, [false, true])
    func anyKindOfLinkOfAnotherNoteKeepsTheAttachmentWhenTheNoteMoves(link: String, locked: Bool) async throws {
        let (folder, session) = try await usageFixture(other: link, locked: locked)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"], "\(link)")
    }

    @Test(.timeLimit(.minutes(1)), arguments: attachmentLinkKinds, [false, true])
    func anyKindOfLinkOfAnotherNoteKeepsTheAttachmentWhenTheNoteIsTrashed(link: String, locked: Bool) async throws {
        let (folder, session) = try await usageFixture(other: link, locked: locked)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        #expect(trashed.others.isEmpty, "\(link)")
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock"))
    }
}
