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
        /// Every file the renderer shows, when it is more than one (an image inside a link).
        var paths: [String]?
        var testDescription: String { markdown }
    }

    static let cases: [Case] = {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/link-destinations.json")
        return (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: fixture))) ?? []
    }()

    /// The path the renderer shows for a destination: a leading `/` is the root of the vault, `.` and `..` segments are
    /// resolved (the model keeps the destination as written, the index resolves it).
    static func rendererPath(_ target: String) -> String {
        var parts: [Substring] = []
        for segment in target.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." { _ = parts.popLast() } else { parts.append(segment) }
        }
        return parts.joined(separator: "/")
    }

    func tree(with path: String) -> TreeItem { tree(with: [path]) }

    /// A vault with the files at `paths` (under their folders) and the files a wrong reading would find: the others
    /// the table writes in links that are not files the renderer shows.
    func tree(with paths: [String], decoys: [String] = ["attachments/other.png"]) -> TreeItem {
        var root = TreeItem(id: "", name: "Vault", kind: .folder, children: [])
        for path in paths + decoys.filter({ !paths.contains($0) }) { root = Self.adding(path, to: root) }
        return TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: root.children + [TreeItem(id: "Note.md", name: "Note.md", kind: .note)])
    }

    /// `folder` with the attachment at `path` (relative to it) added under its folders.
    private static func adding(_ path: String, to folder: TreeItem) -> TreeItem {
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return folder }
        let id = folder.id.isEmpty ? first : folder.id + "/" + first
        var children = folder.children.filter { $0.id != id }
        if parts.count == 1 {
            children.append(TreeItem(id: id, name: first, kind: .attachment))
        } else {
            let child =
                folder.children.first { $0.id == id } ?? TreeItem(id: id, name: first, kind: .folder, children: [])
            children.append(adding(parts.dropFirst().joined(separator: "/"), to: child))
        }
        return TreeItem(id: folder.id, name: folder.name, kind: folder.kind, children: children)
    }

    /// A vault that has the files the cases that are not links write, so that only a wrong reading finds them.
    func treeOfDecoys() -> TreeItem {
        tree(with: ["attachments/photo.png", "attachments/a b.png", "attachments/a.pdf"])
    }

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 30)
    }

    @Test(arguments: AttachmentLinkDestinationTests.cases)
    func protectionFindsTheFileTheRendererShows(_ example: Case) {
        let expected = example.paths ?? example.path.map { [$0] } ?? []
        let tree = expected.isEmpty ? treeOfDecoys() : tree(with: expected)
        let found = AttachmentProtection.attachments(
            in: example.markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found.sorted() == expected.sorted(), "\(example.markdown.debugDescription)")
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
        guard let path = example.path, example.paths == nil else { return nil }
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
                guard let path = example.path, example.paths == nil, let text = redirected(example) else { return nil }
                return Redirect(markdown: example.markdown, rewritten: text, path: copyPath(of: path))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(written) { try? (data + Data("\n".utf8)).write(to: fixtureURL) }
        }
        return (try? JSONDecoder().decode([Redirect].self, from: Data(contentsOf: fixtureURL))) ?? []
    }()

    @Test func everyCaseOfTheTableIsRedirected() {
        #expect(
            Self.cases.count == AttachmentLinkDestinationTests.cases.filter { $0.path != nil && $0.paths == nil }.count)
    }

    @Test(arguments: AttachmentLinkRedirectTests.cases) func theRedirectedLinkIsReadBack(_ example: Redirect) {
        let original = AttachmentLinkDestinationTests.cases.first { $0.markdown == example.markdown }
        #expect(original.flatMap(Self.redirected) == example.rewritten)
        let document = MarkdownDocument(example.rewritten)
        let targets =
            document.links.filter { !$0.target.isEmpty && !$0.isExternal }.map(\.target)
            + document.inlineDestinations.map(\.target)
        // The renderer reads a leading `/` as the root of the vault; the model keeps it (resolved by the index).
        #expect(
            targets.first.map(AttachmentLinkDestinationTests.rendererPath) == example.path,
            "\(example.rewritten.debugDescription)")
    }
}
