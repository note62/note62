import Foundation
import Testing

@testable import MarkdownKit

private func first(_ text: String) -> Link? { MarkdownDocument(text).links.first }

@Test func pageFragmentIsOnlyForPDFTargets() {
    #expect(first("[[Note#page=3]]")?.page == nil && first("[[Note#page=3]]")?.heading == "page=3")
    #expect(first("[[#page=3]]")?.page == nil && first("[[#page=3]]")?.heading == "page=3")
    #expect(first("![[Note#page=3]]")?.heading == "page=3")
    #expect(first("[x](Note.md#page=3)")?.page == nil && first("[x](Note.md#page=3)")?.heading == "page=3")
    #expect(first("[x](#page=3)")?.heading == "page=3")
    #expect(first("![[a.png#page=3]]")?.heading == "page=3")
    #expect(first("![[doc.pdf#page=3]]")?.page == 3)
    #expect(first("[[doc.PDF#page=3]]")?.page == 3)
    #expect(first("[x](doc.pdf#page=4)")?.page == 4)
    #expect(first("[x](My%20doc.pdf#page=4)")?.page == 4)
    #expect(first("[[Verze 1.2#page=3]]")?.page == nil)
    // Block IDs and headings work for every target.
    #expect(first("[[doc.pdf#^id]]")?.blockID == "id" && first("[[Note#Head]]")?.heading == "Head")
}

@Test func embedSizeIsOnlyForImagesAndPDFs() {
    #expect(first("![[a.png|300]]")?.width == 300)
    #expect(first("![[a.pdf|300x200]]")?.height == 200)
    // After a note, an audio file or a video the number is the text.
    for target in ["Note", "Note#Head", "a.mp3", "a.mp4", "a.zip", "Verze 1.2"] {
        let link = first("![[\(target)|300]]")
        #expect(link?.width == nil && link?.text == "300", "\(target)")
    }
    #expect(first("![[Note|popis|300]]")?.text == "popis|300")
}

@Test func frontmatterBlockScalarsKeepTheirLineBreaks() throws {
    func value(_ yaml: String, _ key: String = "a", ending: String = "\n") throws -> FrontmatterValue? {
        let text = "---" + ending + yaml.replacingOccurrences(of: "\n", with: ending) + ending + "---" + ending + "body"
        let note = try #require(MarkdownDocument(text).frontmatter)
        #expect(note.error == nil, "\(yaml.debugDescription)")
        return note[key]
    }
    for ending in ["\n", "\r\n", "\r"] {
        // As the last property: the line break before `---` belongs to the scalar.
        #expect(try value("a: |\n  x\n  y", ending: ending) == .string("x\ny\n"))
        #expect(try value("a: |+\n  x\n", ending: ending) == .string("x\n\n"))
        #expect(try value("a: |-\n  x", ending: ending) == .string("x"))
        #expect(try value("a: >\n  x\n  y", ending: ending) == .string("x y\n"))
        #expect(try value("a: >+\n  x\n", ending: ending) == .string("x\n\n"))
        // Not last.
        #expect(try value("a: |\n  x\nb: 1", ending: ending) == .string("x\n"))
        #expect(try value("a: |+\n  x\n\nb: 1", ending: ending) == .string("x\n\n"))
        #expect(try value("a: |-\n  x\nb: 1", ending: ending) == .string("x"))
        #expect(try value("a: >\n  x\n  y\nb: 1", ending: ending) == .string("x y\n"))
        #expect(try value("a: |\n  x\nb: 1", "b", ending: ending) == .integer(1))
    }
    let note = try #require(MarkdownDocument("---\na: 1\n---\n").frontmatter)
    #expect(note.yaml == "a: 1\n")
}

@Test func frontmatterEdgeCases() throws {
    func frontmatter(_ text: String) -> Frontmatter? { MarkdownDocument(text).frontmatter }
    // Empty, only comments, `...` as the closing mark, a BOM, trailing spaces on the delimiters.
    #expect(frontmatter("---\n---\n")?.entries.isEmpty == true && frontmatter("---\n---\n")?.error == nil)
    #expect(frontmatter("---\n\n\n---\n")?.error == nil)
    #expect(frontmatter("---\na: 1\n...\n")?["a"] == .integer(1))
    #expect(frontmatter("\u{FEFF}---\na: 1\n---")?["a"] == .integer(1))
    #expect(frontmatter("---  \na: 1\n---  \n")?["a"] == .integer(1))
    // Only an opening `---` is no frontmatter, and neither is `....` or an indented delimiter.
    #expect(frontmatter("---") == nil && frontmatter("---\n") == nil && frontmatter("---\na: 1\n") == nil)
    #expect(frontmatter("---\na: 1\n ---\n") == nil && frontmatter("---\na: 1\n....\n") == nil)
    // `...` is not an opening mark.
    #expect(frontmatter("...\na: 1\n---\n") == nil)
    // Tabs are an error with a position, also in the first line of a value.
    let tab = try #require(frontmatter("---\na:\n\t- x\n---\n")?.error)
    #expect(tab.line == 2)
    // A `---` with trailing space closes the frontmatter; what follows is the body.
    #expect(frontmatter("---\na: 1\n--- \nb: 2\n---\n")?["a"] == .integer(1))
}
