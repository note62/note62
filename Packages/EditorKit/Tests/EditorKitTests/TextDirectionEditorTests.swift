import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

#if canImport(AppKit)
import AppKit
#endif

/// The direction of the lines of the editor (docs/03, "Text direction"). All the texts are made up.
@Suite struct LineDirectionTests {
    /// The direction of every line of `text`.
    private func directions(_ text: String) -> [TextDirection?] {
        let tokens = MarkdownTokenizer(text).tokens
        let string = text as NSString
        var result: [TextDirection?] = []
        string.enumerateSubstrings(
            in: NSRange(location: 0, length: string.length), options: [.byLines, .substringNotRequired]
        ) { _, _, line, _ in
            result.append(LineDirection.direction(of: line, in: string, tokens: tokens))
        }
        return result
    }

    @Test func linesRightToLeftAndLinesAsTheyWere() {
        #expect(
            directions("שלום עולם, זו הערה.\nAhoj světe, tohle je poznámka.\nهذه فقرة قصيرة.\n12 345") == [
                .rightToLeft, nil, .rightToLeft, nil,
            ])
    }

    @Test func theWordsDecideNotTheFirstLetter() {
        #expect(directions("iPhone 15 هو هاتف جديد") == [.rightToLeft])
        #expect(directions("שלום, this paragraph is in English") == [.leftToRight])
    }

    @Test func markersOfMarkdownAreNotWords() {
        let text =
            "# כותרת ראשית\n- [x] משימה ראשונה\n> [!note] הערה חשובה\n1. פריט\n| שם | ערך |\nHello #שלום #עולם"
        #expect(directions(text) == Array(repeating: .rightToLeft, count: 6))
    }

    @Test func codeFormulasAndAddressesAreNotWords() {
        #expect(directions("Hello `שלום עולם עוד` world") == [.leftToRight])
        #expect(directions("שלום https://example.com/some/english/path/words") == [.rightToLeft])
        #expect(directions("```js\nconst שלום = 1;\n```") == [nil, .leftToRight, nil])
        #expect(directions("A short $שלום עולם עוד$ formula") == [.leftToRight])
    }

    @Test func delimitersInsideAWordDoNotSplitIt() {
        #expect(directions("Hello ש**לו**ם world") == [.leftToRight])
        #expect(directions("Hello ש==לו==ם world") == [.leftToRight])
        #expect(directions("Hi **שלום עולם עוד** there") == [.rightToLeft])
    }

    @Test func aMarkdownLinkCountsWithItsLabelOnly() {
        #expect(directions("[שלום](https://example.com \"an English link title\")") == [.rightToLeft])
        #expect(directions("[שלום](https://example.com)") == [.rightToLeft])
        #expect(directions("Hello [שלום](https://example.com \"עוד כותרת ארוכה\") world") == [.leftToRight])
    }

    @Test func referencesCountWithTheTextTheyShow() {
        // the preview shows a footnote as a number and a reference link as its text, not its label
        let notes = "שלום [^first] [^second]\n\n[^first]: One.\n[^second]: Two."
        #expect(directions(notes).first == .rightToLeft)
        let links = "שלום [עולם][some english label here]\n\n[some english label here]: https://example.com"
        #expect(directions(links).first == .rightToLeft)
    }

    @Test func aWikilinkToAHeadingShowsItsTargetAndHeadingApart() {
        // the preview shows `English > שלום עולם`
        #expect(directions("[[English#שלום עולם]]") == [.rightToLeft])
        #expect(directions("[[שלום#English heading words]]") == [.leftToRight])
    }

    @Test func aCharacterReferenceCountsAsTheCharacterItStandsFor() {
        #expect(directions("שלום &amp; &amp;") == [.rightToLeft])
        #expect(directions("שלום &#1513;&#1500;&#1493;&#1501; hello world") == [.rightToLeft])
        #expect(directions("שלום &#x5E9;&#x5DC;&#x5D5;&#x5DD; hello world") == [.rightToLeft])
        #expect(directions("שלום & amp; & amp;") == [.leftToRight])
    }

    @Test func inlineHTMLTagsAreNotWordsTheTextBetweenThemIs() {
        // #1011: the names and attributes of the tags decided the line
        #expect(directions("<span title=\"an English tooltip\">שלום עולם</span>") == [.rightToLeft])
        #expect(directions("שלום <span class=\"note\" title=\"English\">עולם</span>") == [.rightToLeft])
        #expect(directions("שלום <!-- some English comment here --> עולם") == [.rightToLeft])
        // text left to right inside tags in a line right to left counts as text
        #expect(directions("שלום עולם <b>English words in bold here</b>") == [.leftToRight])
        // a tag inside a word joins it, as in the preview
        #expect(directions("Hello ש<b>לו</b>ם world") == [.leftToRight])
    }

    @Test func aWikilinkCountsWithTheTextItShows() {
        #expect(directions("Hi [[שלום עולם]]") == [.rightToLeft])
        #expect(directions("Hi [[Some English Note Name|שלום]] עולם") == [.rightToLeft])
        #expect(directions("Hi [[שלום עולם עוד|world]] again") == [.leftToRight])
    }
}

#if canImport(AppKit)
@MainActor @Suite struct EditorDirectionTests {
    private func paragraph(of needle: String, in storage: NSTextStorage) -> NSParagraphStyle? {
        let location = (storage.string as NSString).range(of: needle).location
        return storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    @Test func aLineRightToLeftIsLaidOutFromTheRight() throws {
        let (storage, _) = makeHighlighted(
            "# כותרת\n\nפסקה קצרה בעברית.\n\n- פריט ראשון\n  שורה נוספת\n- Second item\n")
        for needle in ["כותרת", "פסקה", "פריט"] {
            let style = try #require(paragraph(of: needle, in: storage))
            #expect(style.baseWritingDirection == .rightToLeft, "\(needle)")
            #expect(style.alignment == .right, "\(needle)")
        }
        // the hanging indent of the item stays, measured from its start on the right
        #expect(paragraph(of: "פריט", in: storage)?.headIndent == 2 * makeStyle().characterWidth)
        #expect(paragraph(of: "Second", in: storage)?.baseWritingDirection == .natural)
    }

    @Test func aNoteInCzechOrEnglishIsLaidOutAsBefore() {
        let text =
            "# Nákup\n\nDnes koupit **mléko** a `chleba`, viz [[Seznam]].\n\n- [ ] Rohlíky @2026-12-21 #nakup\n"
            + "  pokračování položky\n> [!tip] English callout\n> With text.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n"
        let (storage, _) = makeHighlighted(text)
        let style = makeStyle()
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            let paragraph = value as? NSParagraphStyle
            #expect(paragraph?.baseWritingDirection == .natural)
            #expect(paragraph?.alignment == .natural)
            #expect(paragraph?.headIndent == 0 || paragraph?.headIndent == 6 * style.characterWidth)
        }
    }

    @Test func anEditKeepsTheDirectionOfEveryLine() {
        let (storage, controller) = makeHighlighted("Ahoj\n")
        storage.replaceCharacters(in: NSRange(location: 5, length: 0), with: "שלום עולם\n")
        let fresh = makeHighlighted(storage.string).0
        #expect(paragraph(of: "שלום", in: storage)?.baseWritingDirection == .rightToLeft)
        // the same paragraph styles as a note opened with the text (the fonts may differ where AppKit fixes them)
        for location in 0..<storage.length {
            let edited = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            let opened = fresh.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            #expect(edited == opened, "at \(location)")
        }
        #expect(controller.isFullyStyled)
    }

    /// A laid out line of `text`, right to left as the editor makes it.
    private func line(_ text: String) throws -> NSTextLineFragment {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        let style = makeStyle().paragraphStyle(columns: 0, direction: .rightToLeft)
        view.textStorage?.setAttributedString(
            NSAttributedString(
                string: text, attributes: [.font: NSFont.systemFont(ofSize: 14), .paragraphStyle: style]))
        let manager = try #require(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let fragment = try #require(manager.textLayoutFragment(for: manager.documentRange.location))
        return try #require(fragment.textLineFragments.first)
    }

    @Test func aChipInALineRightToLeftCoversItsCharacters() throws {
        let text = "שלום עולם #תג וגם @2026-12-21\n"
        let fragment = try line(text)
        #expect(ChipLayoutFragment.isRightToLeft(fragment))
        let string = text as NSString
        for needle in ["#תג", "@2026-12-21"] {
            let run = string.range(of: needle)
            let box = ChipLayoutFragment.bounds(of: run, in: fragment, at: .zero)
            let start = fragment.locationForCharacter(at: run.location).x
            // as wide as the letters, inside the line, and the start of the run is on its right side
            #expect(box.width > 10, "\(needle): \(box)")
            #expect(box.minX >= 0 && box.maxX <= fragment.typographicBounds.width + 0.5, "\(needle): \(box)")
            #expect(abs(box.maxX - start) < 0.5 || abs(box.minX - start) < 0.5, "\(needle): \(box)")
        }
    }

    @Test func theHintOfATableIsAfterTheEndOfTheLine() {
        let line = CGRect(x: 0, y: 0, width: 100, height: 17)
        #expect(ChipLayoutFragment.hintX(of: line, width: 40, rightToLeft: false) == 118)
        #expect(ChipLayoutFragment.hintX(of: line, width: 40, rightToLeft: true) == -58)
    }
}
#endif
