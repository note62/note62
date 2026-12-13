#if canImport(AppKit)
import AppKit
import Foundation
import MarkdownKit
import Testing
import ThemeKit

@testable import EditorKit

@MainActor
func makeStyle(_ appearance: Appearance = .light) -> EditorStyle {
    EditorStyle(theme: .note62, appearance: appearance)
}

@MainActor
func makeHighlighted(_ text: String, fully: Bool = true) -> (NSTextStorage, HighlightController) {
    let storage = NSTextStorage()
    let controller = HighlightController(storage: storage, style: makeStyle())
    controller.load(text)
    if fully { controller.styleAllNow() }
    return (storage, controller)
}

/// Waits (running the main actor) until the slices have styled everything.
@MainActor
func waitUntilStyled(_ controller: HighlightController, seconds: Double = 60) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !controller.isFullyStyled, !Task.isCancelled, ContinuousClock.now < deadline { await Task.yield() }
    return controller.isFullyStyled
}

private let attributeKeys: [NSAttributedString.Key] = [
    .font, .foregroundColor, .backgroundColor, .strikethroughStyle, .paragraphStyle, .editorChip,
]

/// The first position where the attributes of two storages differ, or `nil`.
@MainActor
func firstDifference(_ left: NSTextStorage, _ right: NSTextStorage) -> Int? {
    guard left.string == right.string else { return 0 }
    var position = 0
    while position < left.length {
        var leftRange = NSRange()
        var rightRange = NSRange()
        let leftAttributes = left.attributes(at: position, effectiveRange: &leftRange)
        let rightAttributes = right.attributes(at: position, effectiveRange: &rightRange)
        for key in attributeKeys {
            let a = leftAttributes[key]
            let b = rightAttributes[key]
            // AppKit swaps in the emoji font where it fixes the attributes of a storage; that is not ours.
            if key == .font, [a, b].contains(where: { ($0 as? NSFont)?.fontName.contains("Emoji") == true }) {
                continue
            }
            if (a == nil) != (b == nil) { return position }
            if let a, let b, !(a as AnyObject).isEqual(b) { return position }
        }
        position = min(NSMaxRange(leftRange), NSMaxRange(rightRange))
    }
    return nil
}

@MainActor @Suite struct HighlightControllerTests {
    private let sample = """
        ---
        tags: [a]
        ---

        # Title

        Text with **bold**, `code` and #tag @2026-12-11 and [[Link]].

        - [ ] open task
        - [x] done task
            - nested item that is long enough to wrap onto another line of the editor window

        ```swift
        let a = 1 // #notATag
        ```
        """

    @Test func stylesTheNote() throws {
        let (storage, _) = makeHighlighted(sample)
        let string = storage.string as NSString
        let style = makeStyle()
        func attributes(of needle: String, offset: Int = 0) -> [NSAttributedString.Key: Any] {
            storage.attributes(at: string.range(of: needle).location + offset, effectiveRange: nil)
        }
        let title = try #require(attributes(of: "Title")[.font] as? NSFont)
        #expect(title.pointSize == style.fontSize * 1.3)
        let plain = attributes(of: "Text with")
        #expect((plain[.font] as? NSFont)?.pointSize == style.fontSize)
        #expect(attributes(of: "#tag")[.editorChip] as? String == "tag")
        #expect(attributes(of: "@2026-12-11")[.editorChip] as? String == "date")
        #expect(attributes(of: "#notATag")[.editorChip] == nil)
        // A checkbox is plain text in the editor, not a circle drawn over invisible characters.
        let box = attributes(of: "[ ]")
        #expect(box[.foregroundColor] as? NSColor == style.color(.syntaxMarker))
        let done = attributes(of: "[x]")
        #expect(done[.foregroundColor] as? NSColor == style.color(.syntaxStrikethrough))
        #expect(done[.strikethroughStyle] != nil)
        #expect(attributes(of: "code", offset: 0)[.backgroundColor] != nil)
        let bold = try #require(attributes(of: "bold")[.font] as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func continuationLinesOfAListStartUnderTheText() throws {
        let (storage, _) = makeHighlighted(sample)
        let string = storage.string as NSString
        let style = makeStyle()
        let nested = storage.attributes(at: string.range(of: "nested item").location, effectiveRange: nil)
        let paragraph = try #require(nested[.paragraphStyle] as? NSParagraphStyle)
        #expect(paragraph.headIndent == 6 * style.characterWidth)
        let top = storage.attributes(at: string.range(of: "open task").location, effectiveRange: nil)
        #expect((top[.paragraphStyle] as? NSParagraphStyle)?.headIndent == 6 * style.characterWidth)
    }

    @Test func theFirstScreenIsStyledAtOnceAndTheRestInSlices() async throws {
        var text = ""
        for index in 0..<4000 { text += "## Heading \(index)\n\nText with **bold** and #tag.\n\n" }
        let (storage, controller) = makeHighlighted(text, fully: false)
        #expect(!controller.isFullyStyled)
        let head = storage.attributes(at: 3, effectiveRange: nil)
        #expect((head[.font] as? NSFont)?.pointSize == makeStyle().fontSize * 1.11)
        let tail = storage.attributes(at: storage.length - 10, effectiveRange: nil)
        #expect((tail[.font] as? NSFont)?.pointSize == makeStyle().fontSize)
        #expect(await waitUntilStyled(controller))
        let fresh = makeHighlighted(text).0
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func editsGiveTheSameAttributesAsAFullHighlight() async {
        let (storage, controller) = makeHighlighted(sample)
        let edits: [(NSRange, String)] = [
            (NSRange(location: 0, length: 0), "```\n"),
            (NSRange(location: 4, length: 0), "x\n"),
            (NSRange(location: 0, length: 4), ""),
            (NSRange(location: 20, length: 0), "**"),
            (NSRange(location: 40, length: 3), "- [ ] "),
            (NSRange(location: 0, length: 0), "%% open comment\n"),
            (NSRange(location: 0, length: 16), ""),
            (NSRange(location: storage.length - 3, length: 3), "```\n```"),
        ]
        for (range, replacement) in edits {
            let clamped = NSRange(
                location: min(range.location, storage.length),
                length: min(range.length, storage.length - min(range.location, storage.length)))
            storage.replaceCharacters(in: clamped, with: replacement)
            #expect(await waitUntilStyled(controller))
            let fresh = makeHighlighted(storage.string).0
            #expect(
                firstDifference(storage, fresh) == nil,
                "after replacing \(clamped) with \(replacement.debugDescription)")
        }
    }

    @Test func aFenceTypedAtTheTopRestylesTheRestInTheBackground() async {
        var text = ""
        for index in 0..<3000 { text += "Line \(index) with `code`\n" }
        let (storage, controller) = makeHighlighted(text)
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "````\n")
        // The first screen is right at once; below it the old styles stay until the slices get there.
        #expect(
            storage.attributes(at: 10, effectiveRange: nil)[.foregroundColor] as? NSColor
                == makeStyle().color(.syntaxCode))
        #expect(await waitUntilStyled(controller))
        let fresh = makeHighlighted(storage.string).0
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func typingWhileTheNoteIsStillBeingStyled() async {
        var text = ""
        for index in 0..<4000 { text += "## Heading \(index)\n\n- [ ] task #tag\n\n" }
        let (storage, controller) = makeHighlighted(text, fully: false)
        storage.replaceCharacters(in: NSRange(location: 5, length: 0), with: "**")
        storage.replaceCharacters(in: NSRange(location: storage.length - 2, length: 0), with: "```\n")
        storage.replaceCharacters(in: NSRange(location: storage.length / 2, length: 0), with: "x")
        #expect(await waitUntilStyled(controller))
        let fresh = makeHighlighted(storage.string).0
        #expect(firstDifference(storage, fresh) == nil)
    }

    @Test func theLineKindComesFromTheTokens() {
        let (storage, controller) = makeHighlighted(sample)
        let string = storage.string as NSString
        #expect(controller.lineKind(at: string.range(of: "tags").location) == .frontmatter)
        #expect(controller.lineKind(at: string.range(of: "Text with").location) == .plain)
        #expect(controller.lineKind(at: string.range(of: "let a").location) == .code)
        #expect(controller.lineKind(at: string.length) == .code)
    }

    @Test func aNewStyleRestylesTheNote() {
        let (storage, controller) = makeHighlighted(sample)
        let light = storage.attributes(at: (storage.string as NSString).range(of: "bold").location, effectiveRange: nil)
        controller.style = makeStyle(.dark)
        controller.styleAllNow()
        let dark = storage.attributes(at: (storage.string as NSString).range(of: "bold").location, effectiveRange: nil)
        #expect(light[.foregroundColor] as? NSColor != dark[.foregroundColor] as? NSColor)
    }

    @Test func everyColorRoleIsAThemeToken() {
        for role in ColorRole.allCases {
            #expect(ColorToken(rawValue: role.rawValue) != nil, "\(role)")
        }
    }

    @Test func unicodeTextKeepsTheOffsetsRight() async {
        let text = "# 🚲 Kolo\n\nžluťoučký **kůň** 😀 #tag\n\n- [ ] úkol 🚲 @2026-12-11\n"
        let (storage, controller) = makeHighlighted(text)
        storage.replaceCharacters(in: NSRange(location: 2, length: 0), with: "😀")
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "ř")
        #expect(await waitUntilStyled(controller))
        let fresh = makeHighlighted(storage.string).0
        let difference = firstDifference(storage, fresh)
        #expect(difference == nil)
    }
}

@MainActor @Suite struct PlatformLatencyTests {
    @Test func openingAndTypingInAOneMegabyteNote() async {
        let text = megabyteNote()
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        let clock = ContinuousClock()
        let open = clock.measure { controller.load(text) }
        controller.recordsTimings = true
        var typing: [Double] = []
        for (_, start) in [("start", 200), ("middle", text.utf16.count / 2), ("end", text.utf16.count - 5)] {
            var offset = start
            for index in 0..<100 {
                let character = index % 17 == 16 ? " " : "a"
                typing.append(
                    milliseconds(
                        clock.measure {
                            storage.replaceCharacters(in: NSRange(location: offset, length: 0), with: character)
                        }))
                offset += 1
            }
        }
        // A fence in the middle: the lines around it at once, the rest in slices.
        let fence = milliseconds(
            clock.measure {
                storage.replaceCharacters(in: NSRange(location: storage.length / 2, length: 0), with: "\n````\n")
            })
        let rest = await clock.measure { _ = await waitUntilStyled(controller) }
        print(
            """
            EditorKit AppKit: open \(milliseconds(open)) ms, typing p50 \(percentile(typing, 0.5)) ms, \
            p95 \(percentile(typing, 0.95)) ms, max \(typing.max() ?? 0) ms; \
            fence in the middle \(fence) ms, the rest styled in \(milliseconds(rest)) ms
            """)
        #expect(controller.isFullyStyled)
        #expect(milliseconds(open) < 10_000)
        #expect(percentile(typing, 0.5) < 100 && percentile(typing, 0.95) < 300)
        #expect(fence < 3000)
    }
}
#endif
