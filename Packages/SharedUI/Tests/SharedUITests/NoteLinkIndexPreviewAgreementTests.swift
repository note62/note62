import Foundation
import LockKit
import Testing

@testable import SharedUI

/// Protecting a note and drawing it must pick the same file for every wikilink: the preview looks the text of a
/// wikilink up in `targets(from:)` (as written, then in lower case), protection asks `resolveAttachment`.
@Suite struct NoteLinkIndexPreviewAgreementTests {
    private func file(_ path: String) -> TreeItem {
        TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: .attachment)
    }

    private func folder(_ path: String, _ children: [TreeItem]) -> TreeItem {
        TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: .folder, children: children)
    }

    private var index: NoteLinkIndex {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                folder("attachments", [file("attachments/pic.png"), file("attachments/Scan.PDF.n62lock")]),
                folder(
                    "Folder",
                    [
                        TreeItem(id: "Folder/Secret.md", name: "Secret.md", kind: .note),
                        folder("Folder/attachments", [file("Folder/attachments/pic.png")]),
                        file("Folder/only.png"),
                    ]),
                folder("Other", [file("Other/only.png")]),
            ])
        return NoteLinkIndex(root: root)
    }

    /// The text of a wikilink as the preview looks it up.
    private func previewed(_ written: String, from note: String) -> String? {
        let targets = index.targets(from: note)
        return (targets[written] ?? targets[written.lowercased()])?.path
    }

    private func plain(_ path: String?) -> String? { path.map { LockedAttachment.plainPath(of: $0) ?? $0 } }

    @Test func aWikilinkResolvesAsThePreviewDrawsIt() {
        let written = [
            "pic.png", "PIC.PNG", "attachments/pic.png", "Attachments/Pic.png", "Folder/attachments/pic.png",
            "only.png", "Scan.PDF", "attachments/scan.pdf", "missing.png", "/attachments/pic.png",
        ]
        for note in ["Folder/Secret.md", "Inbox.md"] {
            for text in written {
                let protected = index.resolveAttachment(linkTarget: text, isWikilink: true, from: note)?.path
                let drawn = previewed(text, from: note)
                if let drawn {
                    #expect(plain(protected) == drawn, "\(text) from \(note)")
                }
            }
        }
    }

    @Test func aPathWikilinkNamesTheFileFromTheRootEvenWhenTheNoteFolderHasAnother() {
        let found = index.resolveAttachment(
            linkTarget: "attachments/pic.png", isWikilink: true, from: "Folder/Secret.md")
        #expect(found?.path == "attachments/pic.png")
        // A Markdown link is relative to the note, as before.
        let markdown = index.resolveAttachment(
            linkTarget: "attachments/pic.png", isWikilink: false, from: "Folder/Secret.md")
        #expect(markdown?.path == "Folder/attachments/pic.png")
    }

    @Test func aBareNameTakesTheNearestFileAndAProtectedOneKeepsItsStoredPath() {
        #expect(
            index.resolveAttachment(linkTarget: "pic.png", isWikilink: true, from: "Folder/Secret.md")?.path
                == "Folder/attachments/pic.png")
        #expect(
            index.resolveAttachment(linkTarget: "attachments/scan.pdf", isWikilink: true, from: "Inbox.md")?.path
                == "attachments/Scan.PDF.n62lock")
    }
}
