import Foundation
import Testing

@testable import SharedUI

/// Property edits next to values of every shape: a neighbour is always editable, the property itself is edited
/// exactly or refused, and no comment is made of a part of a value.
@Suite struct FrontmatterShapeTests {
    /// One property `a` (written as `source`, possibly over several lines) followed by `b: 1`.
    struct Shape {
        var source: String
        /// What may follow `a: nova` on the first line after the edit; nil when the edit has to be refused.
        var tail: String?
        var before = ""
        /// The lines after the first one that stay as they are (comments after the value).
        var kept = ""
    }

    private static let shapes: [Shape] = [
        Shape(source: "a: plain # c", tail: " # c"),
        Shape(source: "a: plain\t# c", tail: "\t# c"),
        Shape(source: "a: x#y", tail: ""),
        Shape(source: "a: rock 'n' roll # c", tail: " # c"),
        Shape(source: "a: hello, 'world", tail: ""),
        Shape(source: "a: it's # c", tail: " # c"),
        Shape(source: "a: !!str \"x # still value\"", tail: ""),
        Shape(source: "a: !!str x # c", tail: ""),
        Shape(source: "a: &anchor \"x # still value\"", tail: ""),
        Shape(source: "a: &anchor x # c", tail: ""),
        Shape(source: "a: *anchor # c", tail: "", before: "z: &anchor 1\n"),
        Shape(source: "a: [1, 'x # y'] # c", tail: ""),
        Shape(source: "a: {k: 'v # w'} # c", tail: ""),
        Shape(source: "a: [1,\n  2] # c", tail: ""),
        Shape(source: "a: 'it''s # still value'", tail: ""),
        Shape(source: "a: 'it''s # still value' # c", tail: " # c"),
        Shape(source: "a:\t\"x # y\" # c", tail: " # c"),
        Shape(source: "a: \"say \\\"hi\\\" # y\" # c", tail: " # c"),
        Shape(source: "a: \"two\n  lines # x\" # c", tail: ""),
        Shape(source: "a: |\n  # x\n  \"q", tail: ""),
        Shape(source: "a: >-\n  ? x\n  # x", tail: ""),
        Shape(source: "a: |  # c\n  text", tail: ""),
        Shape(source: "a:\n  |\n    \"unclosed", tail: ""),
        Shape(source: "a:\n  - |\n    \"literal", tail: ""),
        Shape(source: "a: |\n  # secret value", tail: ""),
        Shape(source: "a: |\n  #\n\n  #", tail: ""),
        Shape(source: "a: |\n  ?", tail: ""),
        Shape(source: "a: >-\n  ? x\n  ?\n  - y\n  z: w", tail: ""),
        Shape(source: "a: |\n  ---\n  ...\n  & *x !t\n  : v", tail: ""),
        Shape(source: "a: |2\n   indented more\n\n  # more", tail: ""),
        Shape(source: "a: !!str |\n  # t\n  ?", tail: ""),
        Shape(source: "a:\n  |\n    # t\n    ?", tail: ""),
        Shape(source: "a:\n  # c\n  |\n  # t", tail: ""),
        Shape(source: "a: \"x\"\n  # keep", tail: "", kept: "\n  # keep"),
        Shape(source: "a: 'x'\n# keep\n  # keep too", tail: "", kept: "\n# keep\n  # keep too"),
        Shape(source: "a: plain\n  # keep", tail: "", kept: "\n  # keep"),
        Shape(source: "a:\n# comment\n  |\n    content", tail: ""),
        Shape(source: "a:\n  # comment\n\n  |\n    # content", tail: ""),
        Shape(source: "a: [1,\n# c\n\n  2]", tail: ""),
        Shape(source: "a:\n# c\n  - 1\n\n  - 2", tail: ""),
        Shape(source: "a: \"two\n\n  lines\"", tail: ""),
        Shape(source: "a:\n  - |\n    # x", tail: nil),
        Shape(source: "a: # c\n  - 1\n  - 2", tail: " # c"),
        Shape(source: "a: \"hello\n? world\nend\"", tail: nil),
        Shape(source: "a: 'one\n# two\n? three'", tail: nil),
    ]

    @Test(arguments: [false, true]) func noShapeMakesACommentThatWasNotOne(crlf: Bool) throws {
        for shape in Self.shapes {
            func note(_ body: String) -> String {
                let text = "---\n" + shape.before + body + "---\n"
                return crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
            }
            let eol = crlf ? "\r\n" : "\n"
            let original = note(shape.source + "\nb: 1\n")
            // The neighbour is always editable, byte for byte.
            #expect(
                FrontmatterEditing.setting(.number("2"), for: "b", in: original) == note(shape.source + "\nb: 2\n"),
                "edit of b in \(shape.source)")
            #expect(
                FrontmatterEditing.removing("b", from: original) == note(shape.source + "\n"),
                "removal of b in \(shape.source)")
            // The property itself is edited to the exact result, or refused; never damaged.
            let edited = FrontmatterEditing.setting(.text("nova"), for: "a", in: original)
            if let tail = shape.tail {
                #expect(
                    edited == note("a: nova" + tail + shape.kept + "\nb: 1\n"),
                    "edit of a in \(shape.source) (\(eol.count))")
            } else {
                #expect(edited == nil, "edit of a in \(shape.source)")
            }
        }
    }

    @Test func aCommentThatIsPartOfABlockScalarIsNotKept() {
        let text = "---\na: |\n  x # not a comment\nb: 1\n---\n"
        #expect(FrontmatterEditing.setting(.text("nova"), for: "a", in: text) == "---\na: nova\nb: 1\n---\n")
    }

    @Test func removingAQuotedValueKeepsTheCommentThatFollowsIt() {
        let text = "---\na: \"x\"\n  # keep\nb: 1\n---\n"
        #expect(FrontmatterEditing.removing("a", from: text) == "---\n  # keep\nb: 1\n---\n")
        let header = "---\na:\n# comment\n  |\n    content\nb: 1\n---\n"
        #expect(FrontmatterEditing.removing("a", from: header) == "---\nb: 1\n---\n")
        #expect(FrontmatterEditing.setting(.text("new"), for: "a", in: header) == "---\na: new\nb: 1\n---\n")
    }
}
