import Foundation
import Testing

@testable import SharedUI

/// Protection must find the file the preview shows for a Markdown link. The table is the one that
/// `Web/test/link-destinations.test.js` checks against the real renderer: `path` is what the renderer shows.
@Suite struct AttachmentLinkDestinationTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var markdown: String
        var path: String
        var testDescription: String { markdown }
    }

    static let cases: [Case] = {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/link-destinations.json")
        return (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: fixture))) ?? []
    }()

    private func tree(with path: String) -> TreeItem {
        // The attachment lies under its folders, as in a vault.
        var item = TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: .attachment)
        var folder = (path as NSString).deletingLastPathComponent
        while !folder.isEmpty {
            item = TreeItem(id: folder, name: (folder as NSString).lastPathComponent, kind: .folder, children: [item])
            folder = (folder as NSString).deletingLastPathComponent
        }
        return TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [item, TreeItem(id: "Note.md", name: "Note.md", kind: .note)])
    }

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 30)
    }

    @Test(arguments: AttachmentLinkDestinationTests.cases)
    func protectionFindsTheFileTheRendererShows(_ example: Case) {
        let tree = tree(with: example.path)
        let found = AttachmentProtection.attachments(
            in: example.markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [example.path], "\(example.markdown.debugDescription)")
    }
}
