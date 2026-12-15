import Foundation
import Testing

@testable import PreviewKit
@testable import SharedUI

/// A note that writes `note62://vault/…` shows that file: the renderer keeps the URL and the preview serves the file
/// (`PreviewSchemeHandler`). Protection must find it, redirect it to a copy, and the handler must serve what the
/// table says. `Fixtures/Conformance/vault-urls.json` is checked against the real renderer in
/// `Web/test/vault-urls.test.js` (the URL it emits, the file it names, the redirected text).
@Suite struct VaultURLProtectionTests {
    struct Case: Codable, Sendable, CustomTestStringConvertible {
        var markdown: String
        /// What the renderer emits (an image, a link or a style); `nil` when it shows nothing.
        var url: String?
        /// The file of the vault the URL names; `nil` when it names none.
        var served: String?
        /// More files of the vault the same text shows (a `srcset`, a `poster` and a `src`).
        var also: [String]?
        /// `false` when the handler gets the URL in another form than the table shows (a browser resolves dot
        /// segments, and writes the scheme and the host in lower case, before the request).
        var handled: Bool?
        /// The text of the note redirected to the copy of `served`, and the copy.
        var rewritten: String?
        var copy: String?
        var testDescription: String { markdown }
    }

    private static let fixtureURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Conformance/vault-urls.json")

    static func copyPath(of path: String) -> String { AttachmentLinkRedirectTests.copyPath(of: path) }

    static func redirected(_ example: Case) -> String? {
        guard let served = example.served else { return nil }
        let tree = AttachmentLinkDestinationTests().tree(with: served)
        let name = (copyPath(of: served) as NSString).lastPathComponent
        let result = AttachmentProtection.redirectedText(
            example.markdown, of: "Note.md", tree: tree, renames: [served: name])
        if case .rewritten(let text) = result { return text }
        return nil
    }

    static let cases: [Case] = {
        let decoded = (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: fixtureURL))) ?? []
        guard ProcessInfo.processInfo.environment["VAULT_URL_WRITE"] != nil else { return decoded }
        let written = decoded.map { example -> Case in
            var example = example
            example.rewritten = redirected(example)
            example.copy = example.served.map(copyPath(of:))
            return example
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(written) { try? (data + Data("\n".utf8)).write(to: fixtureURL) }
        return written
    }()

    @Test func theTableIsThere() {
        #expect(Self.cases.count > 25)
    }

    @Test(arguments: VaultURLProtectionTests.cases) func protectionFindsTheFileTheUrlNames(_ example: Case) {
        let expected = (example.served.map { [$0] } ?? []) + (example.also ?? [])
        let tests = AttachmentLinkDestinationTests()
        let tree = expected.isEmpty ? tests.treeOfDecoys() : tests.tree(with: expected)
        let found = AttachmentProtection.attachments(
            in: example.markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found.sorted() == expected.sorted(), "\(example.markdown.debugDescription)")
    }

    @Test(arguments: VaultURLProtectionTests.cases.filter { $0.url != nil })
    func theHandlerServesTheFileTheTableNames(_ example: Case) throws {
        let vault = try TempFolder()
        let app = try TempFolder()
        for path in [example.served, "attachments/photo.png"].compactMap({ $0 }) {
            try vault.writeBytes(path, [1, 2, 3])
        }
        let url = try #require(URL(string: example.url ?? ""))
        let result = PreviewSchemeHandler.resolve(url: url, appRoot: app.url, vaultRoot: vault.url)
        if let served = example.served, example.handled != false {
            let file = vault.url.appendingPathComponent(served).resolvingSymlinksInPath()
            #expect(result == .file(file), "\(example.url ?? "")")
        } else if example.served == nil {
            if case .file = result { Issue.record("the handler serves \(example.url ?? "")") }
        }
    }

    @Test(arguments: VaultURLProtectionTests.cases.filter { $0.served != nil })
    func aLinkRedirectedToTheCopyShowsTheCopy(_ example: Case) throws {
        let served = try #require(example.served)
        let rewritten = try #require(Self.redirected(example))
        #expect(rewritten == example.rewritten, "run once with VAULT_URL_WRITE=1 after a change of the table")
        #expect(example.copy == Self.copyPath(of: served))
        let tree = AttachmentLinkDestinationTests().tree(with: Self.copyPath(of: served))
        let found = AttachmentProtection.attachments(
            in: rewritten, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [Self.copyPath(of: served)], "\(rewritten.debugDescription)")
    }
}
