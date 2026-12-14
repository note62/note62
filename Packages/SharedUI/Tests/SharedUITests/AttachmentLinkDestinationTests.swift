import Foundation
import MarkdownKit
import Testing

@testable import SharedUI

/// Protection must find the file the preview shows for a Markdown link. The table is the one that
/// `Web/test/link-destinations.test.js` checks against the real renderer: `path` is what the renderer shows.
@Suite struct AttachmentLinkDestinationTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var markdown: String
        /// What the renderer shows; `nil` when the text is not a link to a file at all (a blank line inside it).
        var path: String?
        var testDescription: String { markdown }
    }

    static let cases: [Case] = {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/link-destinations.json")
        return (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: fixture))) ?? []
    }()

    func tree(with path: String) -> TreeItem {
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

    /// A vault that has the files the cases that are not links write, so that only a wrong reading finds them.
    func treeOfDecoys() -> TreeItem {
        let files = ["photo.png", "a b.png", "a.pdf"].map {
            TreeItem(id: "attachments/\($0)", name: $0, kind: .attachment)
        }
        return TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                TreeItem(id: "attachments", name: "attachments", kind: .folder, children: files),
                TreeItem(id: "Note.md", name: "Note.md", kind: .note),
            ])
    }

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 30)
    }

    @Test(arguments: AttachmentLinkDestinationTests.cases)
    func protectionFindsTheFileTheRendererShows(_ example: Case) {
        let tree = example.path.map { tree(with: $0) } ?? treeOfDecoys()
        let found = AttachmentProtection.attachments(
            in: example.markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == example.path.map { [$0] } ?? [], "\(example.markdown.debugDescription)")
    }
}

/// Writing a link back: the destination of every case of the table is redirected to a copy next to the file, and the
/// result is read by the model here and by the renderer in `Web/test/link-destinations.test.js`. The redirected
/// texts are kept in `Fixtures/Conformance/link-redirects.json` (written again with `LINK_REDIRECT_WRITE=1`).
@Suite struct AttachmentLinkRedirectTests {
    struct Redirect: Codable, Sendable, CustomTestStringConvertible {
        var markdown: String
        var rewritten: String
        /// The path the redirected link must show: the copy, in the folder of the file.
        var path: String
        var testDescription: String { markdown }
    }

    private static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Conformance/link-redirects.json")

    static func copyPath(of path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent as NSString
        let copy = "\(name.deletingPathExtension)-2.\(name.pathExtension)"
        return folder.isEmpty ? copy : folder + "/" + copy
    }

    static func redirected(_ example: AttachmentLinkDestinationTests.Case) -> String? {
        guard let path = example.path else { return nil }
        let tree = AttachmentLinkDestinationTests().tree(with: path)
        let result = AttachmentProtection.redirectedText(
            example.markdown, of: "Note.md", tree: tree,
            renames: [path: (copyPath(of: path) as NSString).lastPathComponent])
        if case .rewritten(let text) = result { return text }
        return nil
    }

    static let cases: [Redirect] = {
        if ProcessInfo.processInfo.environment["LINK_REDIRECT_WRITE"] != nil {
            let written = AttachmentLinkDestinationTests.cases.compactMap { example -> Redirect? in
                guard let path = example.path, let text = redirected(example) else { return nil }
                return Redirect(markdown: example.markdown, rewritten: text, path: copyPath(of: path))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(written) { try? (data + Data("\n".utf8)).write(to: fixtureURL) }
        }
        return (try? JSONDecoder().decode([Redirect].self, from: Data(contentsOf: fixtureURL))) ?? []
    }()

    @Test func everyCaseOfTheTableIsRedirected() {
        #expect(Self.cases.count == AttachmentLinkDestinationTests.cases.filter { $0.path != nil }.count)
    }

    @Test(arguments: AttachmentLinkRedirectTests.cases) func theRedirectedLinkIsReadBack(_ example: Redirect) {
        let original = AttachmentLinkDestinationTests.cases.first { $0.markdown == example.markdown }
        #expect(original.flatMap(Self.redirected) == example.rewritten)
        let document = MarkdownDocument(example.rewritten)
        let targets =
            document.links.filter { !$0.target.isEmpty && !$0.isExternal }.map(\.target)
            + document.multilineDestinations.map(\.target)
        // The renderer reads a leading `/` as the root of the vault; the model keeps it (resolved by the index).
        #expect(
            targets.first.map { String($0.drop(while: { $0 == "/" })) } == example.path,
            "\(example.rewritten.debugDescription)")
    }
}
