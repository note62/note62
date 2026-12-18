import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct ExternalFileAttachmentsTests {
    private func references(
        _ text: String, in folder: TempFolder, note: String = "Note.md"
    ) -> [ExternalFileReference] {
        ExternalFileAttachments.references(
            in: text, folder: folder.url, excluding: folder.url.appendingPathComponent(note))
    }

    private func names(_ list: [ExternalFileReference]) -> [String] { list.map { $0.file.lastPathComponent } }

    @Test func findsImagesLinksAndEmbedsOfFilesBelowTheFolder() throws {
        let folder = try TempFolder()
        try folder.write("img/pic.png", "x")
        try folder.write("doc.pdf", "x")
        try folder.write("attachments/shot.jpg", "x")
        let text = "![a](img/pic.png) and [doc](doc.pdf \"title\") and ![[shot.jpg|300]]\n"
        let found = references(text, in: folder)
        #expect(names(found) == ["pic.png", "doc.pdf", "shot.jpg"])
        let nsText = text as NSString
        #expect(nsText.substring(with: found[0].range) == "img/pic.png")
        #expect(nsText.substring(with: found[1].range) == "doc.pdf")
        #expect(nsText.substring(with: found[2].range) == "shot.jpg")
    }

    @Test func leavesWebNotesMissingFilesAndPathsOutsideAlone() throws {
        let folder = try TempFolder()
        try folder.write("Sub/Note.md", "x")
        try folder.write("Sub/Other.md", "x")
        try folder.write("Sub/ok.png", "x")
        try folder.write("secret.png", "x")
        let sub = folder.url.appendingPathComponent("Sub")
        let text = """
            ![w](https://example.com/a.png) [m](mailto:a@b.cz) [n](Other.md) ![x](missing.png) ![up](../secret.png)
            ![abs](/etc/hosts) [h](#heading) ![[Other]] ![ok](ok.png) ![self](Note.md) ![empty]()
            """
        let found = ExternalFileAttachments.references(
            in: text, folder: sub, excluding: sub.appendingPathComponent("Note.md"))
        #expect(names(found) == ["ok.png"])
    }

    @Test func aSymbolicLinkDoesNotLeadOutOfTheFolder() throws {
        let folder = try TempFolder()
        let outside = try TempFolder()
        try outside.write("private.png", "x")
        try folder.write("Sub/Note.md", "x")
        let sub = folder.url.appendingPathComponent("Sub")
        try FileManager.default.createSymbolicLink(
            at: sub.appendingPathComponent("link.png"),
            withDestinationURL: outside.url.appendingPathComponent("private.png"))
        let found = ExternalFileAttachments.references(
            in: "![l](link.png)", folder: sub, excluding: sub.appendingPathComponent("Note.md"))
        #expect(found.isEmpty)
    }

    @Test func decodesPercentEncodingAndKeepsTheFragment() throws {
        let folder = try TempFolder()
        try folder.write("my pic.png", "x")
        try folder.write("a.pdf", "x")
        let text = "![a](my%20pic.png) [b](<my pic.png>) [c](a.pdf#page=2)"
        let found = references(text, in: folder)
        #expect(names(found) == ["my pic.png", "my pic.png", "a.pdf"])
        #expect((text as NSString).substring(with: found[2].range) == "a.pdf")
    }

    @Test func ignoresCodeBlocksAndSpans() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        let text = "```\n![a](a.png)\n```\n`![a](a.png)` and ![a](a.png)\n"
        let found = references(text, in: folder)
        #expect(found.count == 1)
        #expect(found[0].range.location > 30)
    }

    @Test func takesParenthesesInTheNameAndSkipsCodeWithLongerRuns() throws {
        let folder = try TempFolder()
        try folder.write("chart(1).png", "x")
        try folder.write("a.png", "x")
        let text = "![chart](chart(1).png) ![e](chart\\(1\\).png)\n``example ` ![a](a.png)`` and `x` ![a](a.png)\n"
        let found = references(text, in: folder)
        #expect(names(found) == ["chart(1).png", "chart(1).png", "a.png"])
        #expect((text as NSString).substring(with: found[0].range) == "chart(1).png")
        let result = ExternalFileAttachments.rewritten(
            text, references: found, stored: [found[0].file: "attachments/chart-1.png"], note: "N.md")
        #expect(result.hasPrefix("![chart](attachments/chart-1.png) ![e](attachments/chart-1.png)"))
        #expect(result.contains("``example ` ![a](a.png)``"))
    }

    @Test func ignoresIndentedCodeButNotAListContinuation() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        try folder.write("b.png", "x")
        let code = "Example:\n\n    ![a](a.png)\n\ntext\n"
        #expect(references(code, in: folder).isEmpty)
        let list = "- item\n\n    ![b](b.png)\n"
        #expect(names(references(list, in: folder)) == ["b.png"])
        // A line indented right after a paragraph line continues it: it is not code.
        #expect(names(references("text\n    ![b](b.png)\n", in: folder)) == ["b.png"])
    }

    @Test func ignoresFencedCodeInABlockquote() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        #expect(references("> ~~~\n> ![](a.png)\n> ~~~\n", in: folder).isEmpty)
        #expect(names(references("> ~~~\n> x\n> ~~~\n> ![](a.png)\n", in: folder)) == ["a.png"])
    }

    @Test func decodesCharacterReferencesInTheDestination() throws {
        let folder = try TempFolder()
        try folder.write("AT&T.png", "x")
        let text = "![logo](AT&amp;T.png) ![n](AT&#38;T.png) ![h](AT&#x26;T.png)"
        let found = references(text, in: folder)
        #expect(names(found) == ["AT&T.png", "AT&T.png", "AT&T.png"])
        #expect((text as NSString).substring(with: found[0].range) == "AT&amp;T.png")
    }

    @Test func aLabelThatSpansLinesStillGivesTheDestination() throws {
        let folder = try TempFolder()
        try folder.write("pic.png", "x")
        #expect(names(references("![multi\nline](pic.png)\n", in: folder)) == ["pic.png"])
        // A stray `](` in another paragraph has no label.
        #expect(references("text\n\nx](pic.png)\n", in: folder).isEmpty)
    }

    @Test func aLinkedImageHasTwoDestinations() throws {
        let folder = try TempFolder()
        try folder.write("cover.png", "x")
        try folder.write("doc.pdf", "x")
        let text = "[![cover](cover.png)](doc.pdf)"
        let found = references(text, in: folder)
        #expect(names(found) == ["cover.png", "doc.pdf"])
        #expect((text as NSString).substring(with: found[1].range) == "doc.pdf")
    }

    @Test func rewritesTheReferencesAndKeepsTheRest() throws {
        let folder = try TempFolder()
        try folder.write("img/pic.png", "x")
        try folder.write("a b.pdf", "x")
        let text = "![a](img/pic.png) [d](a%20b.pdf#page=2) ![[pic.png|20]] ![w](https://x.cz/a.png)"
        let found = references(text, in: folder)
        let pic = found[0].file
        let pdf = found[1].file
        let result = ExternalFileAttachments.rewritten(
            text, references: found,
            stored: [
                pic: "Projects/attachments/pic-2026-12-18-1000.png",
                pdf: "Projects/attachments/a b-2026-12-18-1000.pdf",
            ],
            note: "Projects/Note.md")
        #expect(
            result
                == "![a](attachments/pic-2026-12-18-1000.png) [d](attachments/a%20b-2026-12-18-1000.pdf#page=2) ![[pic.png|20]] ![w](https://x.cz/a.png)"
        )
    }

    @Test func aFileThatWasNotStoredKeepsItsReference() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        let text = "![a](a.png)"
        #expect(
            ExternalFileAttachments.rewritten(text, references: references(text, in: folder), stored: [:], note: "N.md")
                == text)
    }

    @Test func wikilinkEmbedGetsTheNameOfTheCopy() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        let text = "![[a.png|200]]"
        let found = references(text, in: folder)
        let result = ExternalFileAttachments.rewritten(
            text, references: found, stored: [found[0].file: "X/attachments/a-2026-12-18-1000.png"], note: "X/N.md")
        #expect(result == "![[a-2026-12-18-1000.png|200]]")
    }

    @Test func takesEachFileOnceAndNoMoreThanTheLimit() throws {
        let folder = try TempFolder()
        try folder.write("a.png", "x")
        let found = references("![](a.png) ![[a.png]] [x](a.png)", in: folder)
        #expect(found.count == 3)
        #expect(ExternalFileAttachments.files(of: found).count == 1)
    }
}
