import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The links of a note from outside the vault that name local files (#787): found by the parser of the editor, never
/// by searching the text.
@Suite struct ExternalAttachmentsTests {
    private func paths(_ text: String) -> [String] {
        ExternalAttachments.references(in: text).map(\.path)
    }

    @Test func findsImagesLinksAndWikiEmbeds() {
        let text = "![a](img/a.png) [doc](doc.pdf) ![[shot.jpg]] ![[sub/b.png|300]]\n"
        #expect(paths(text) == ["img/a.png", "doc.pdf", "shot.jpg", "sub/b.png"])
    }

    @Test func leavesWebAddressesNotesAbsoluteAndEscapingPaths() {
        let text =
            "[w](https://a.cz/x.pdf) [n](Other.md) [[Note]] ![[Other]] "
            + "[abs](/etc/x.pdf) ![o](../x.png) [h](#top)\n"
        #expect(paths(text).isEmpty)
    }

    @Test func aPathIsNormalizedAndStaysBelowTheFolder() {
        #expect(paths("![a](./img/../pic.png) ![b](a/../../x.png)") == ["pic.png"])
    }

    @Test func parenthesesInADestinationAreOneDestination() {
        #expect(paths("![chart](chart(1).png) [x](<a (b).pdf>)") == ["chart(1).png", "a (b).pdf"])
    }

    @Test func codeIsNotSearched() {
        let text = """
            ``example ` ![a](a.png)``

                ![b](b.png)

            > ~~~
            > ![c](c.png)
            > ~~~

            ```
            ![d](d.png)
            ```

            %% ![e](e.png) %%

            ![real](real.png)
            """
        #expect(paths(text) == ["real.png"])
    }

    @Test func aLinkedImageGivesTheImageAndTheLink() {
        #expect(paths("[![cover](cover.png)](doc.pdf)") == ["cover.png", "doc.pdf"])
    }

    @Test func aLabelAndADestinationMaySpanLines() {
        #expect(paths("![multi\nline](pic.png)") == ["pic.png"])
        #expect(paths("![p](\npic.png\n)\n> [t](doc.pdf\n> \"title\")") == ["pic.png", "doc.pdf"])
        // A link on one line is not taken twice.
        #expect(paths("![a](a.png)\n![b](b.png)") == ["a.png", "b.png"])
    }

    @Test func aFragmentWrittenAsACharacterReferenceIsKept() {
        let references = ExternalAttachments.references(in: "[doc](doc.pdf&#35;page=3)")
        #expect(references.map(\.path) == ["doc.pdf"])
        #expect(references.map(\.suffix) == ["#page=3"])
    }

    @Test func aFragmentWithMoreParametersIsKeptWhole() {
        let references = ExternalAttachments.references(in: "[doc](doc.pdf#page=3&zoom=150)")
        #expect(references.map(\.suffix) == ["#page=3&zoom=150"])
    }

    @Test func anOpenerInCodeAndALinkInsideATitleAreNoLinks() {
        #expect(paths("`[` x\ntext](pic.png)").isEmpty)
        #expect(paths("[label](foo.png\n \"title [example](bar.png)\")") == ["foo.png"])
        // A link in the label of a link that spans lines is a link.
        #expect(paths("[![a](x.png)\nb](y.pdf)") == ["x.png", "y.pdf"])
    }

    @Test func anEscapedOrUnmatchedBracketIsNoLink() {
        #expect(paths("\\[example](pic.png)\nnext").isEmpty)
        #expect(paths("[a] b](pic.png)\nnext").isEmpty)
    }

    @Test func aReferenceDefinitionIsTheDestination() {
        let text = "![photo][p] and ![again][p]\n\n[p]: pic.png \"Title\"\n"
        let references = ExternalAttachments.references(in: text)
        #expect(references.map(\.path) == ["pic.png"])
        let range = references[0].range
        #expect(String(text.utf16.dropFirst(range.lowerBound).prefix(range.count))! == "pic.png")
    }

    @Test func characterReferencesAndEscapesAreDecoded() {
        #expect(paths("![logo](AT&amp;T.png) ![b](a%20b.png)") == ["AT&T.png", "a b.png"])
    }

    @Test func aFragmentStaysOutOfThePathAndInTheSuffix() {
        let references = ExternalAttachments.references(in: "[doc](doc.pdf#page=3) ![[doc.pdf#page=4]]")
        #expect(references.map(\.path) == ["doc.pdf", "doc.pdf"])
        #expect(references.map(\.suffix) == ["#page=3", "#page=4"])
        #expect(references.map(\.isWiki) == [false, true])
    }

    @Test func thousandsOfLinksAreReadOnceAndOnlyTheFirstFilesAreTaken() {
        var text = ""
        for index in 0..<5000 { text += "![](img\(index % 400).png)\n" }
        let references = ExternalAttachments.references(in: text)
        #expect(Set(references.map(\.path)).count == ExternalAttachments.maximumFiles)
        // Every link to a file that is taken is there, the others are left alone.
        #expect(references.count == 12 * ExternalAttachments.maximumFiles + 200)
    }

    @Test func rewritingReplacesOnlyTheDestinationsByTheirOffsets() {
        let text = "é ![a](a.png) 😀 [[x]] ![[a.png#p]]\n"
        let references = ExternalAttachments.references(in: text)
        let result = ExternalAttachments.rewritten(text, references: references) { reference in
            reference.isWiki ? "NEW.png" + reference.suffix : "attachments/new.png"
        }
        #expect(result == "é ![a](attachments/new.png) 😀 [[x]] ![[NEW.png#p]]\n")
    }

    @Test func aLinkWithoutAReplacementStays() {
        let text = "![a](a.png) ![b](b.png)"
        let result = ExternalAttachments.rewritten(text, references: ExternalAttachments.references(in: text)) {
            $0.path == "b.png" ? "x/b.png" : nil
        }
        #expect(result == "![a](a.png) ![b](x/b.png)")
    }
}
