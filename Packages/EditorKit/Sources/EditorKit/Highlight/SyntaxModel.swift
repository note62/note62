import Foundation
import MarkdownKit

/// The tokens of the text in the editor, kept up to date with its edits. A thin layer over
/// `MarkdownTokenizer`; the AppKit / UIKit part feeds it with the edits of the text storage.
public struct SyntaxModel: Sendable {
    private var tokenizer: MarkdownTokenizer

    public init(_ text: String) {
        tokenizer = MarkdownTokenizer(text)
    }

    /// Length of the text in UTF-16 code units; equal to the length of the text storage.
    public var length: Int { tokenizer.utf16Count }

    /// Lines after the last update still have tokens from before the edit.
    public var needsRecompute: Bool { tokenizer.needsRecompute }

    /// All tokens (tests, and a full highlight).
    public var tokens: [Token] { tokenizer.tokens }

    public func tokens(in range: Range<Int>) -> [Token] { tokenizer.tokens(in: range) }

    /// The fenced code block that has the line at `offset` among its lines (fences included), if any.
    public func codeBlockExtent(containingLineAt offset: Int) -> CodeBlockExtent? {
        tokenizer.codeBlockExtent(containingLineAt: offset)
    }

    /// Applies an edit of the text (UTF-16 offsets, as `NSTextStorage` reports them).
    @discardableResult
    public mutating func replace(
        _ range: Range<Int>, with replacement: String, budget: Int? = nil
    ) -> MarkdownTokenizer.Update {
        tokenizer.replace(range, with: replacement, budget: budget)
    }

    /// Scans on after an edit whose budget ran out.
    @discardableResult
    public mutating func continueRecompute(maxLines: Int?) -> MarkdownTokenizer.Update? {
        tokenizer.continueRecompute(maxLines: maxLines)
    }

    /// The empty line after the last line break has no characters, so no token tells what block it is in. A copy
    /// of the model with one character typed there answers (a fence that is still open, a table).
    private func emptyLastLineKind(at offset: Int) -> LineKind {
        guard offset == length, offset > 0 else { return .plain }
        var copy = self
        copy.replace(offset..<offset, with: "x")
        return copy.lineKind(in: offset..<(offset + 1))
    }

    /// Whether the line at `location` is a row of a table and the line below it is none: the end of the table
    /// by the tokens, not by reading the text. Finish `continueRecompute` first when `needsRecompute`.
    public func isLastTableLine(at location: Int, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: min(max(location, 0), text.length), length: 0))
        guard line.length > 0, lineKind(in: line.location..<NSMaxRange(line)) == .table else { return false }
        let next = NSMaxRange(line)
        guard next < text.length else { return true }
        let below = text.lineRange(for: NSRange(location: next, length: 0))
        let range = below.location..<NSMaxRange(below)
        guard lineKind(in: range) == .table else { return true }
        // The line below belongs to the table only as a row: the header of another table and the caption of this one
        // (MultiMarkdown, `[text]`) do not count.
        if tokenizer.tokens(in: range).contains(where: { $0.kind == .tableHeader }) { return true }
        let content = text.lineParts(at: below.location).content
        let prefix = TableNavigation.prefixLength(of: text.substring(with: content))
        let start = content.location + min(prefix, content.length)
        return TableAlign.isCaption(text, content, at: start)
    }

    /// What the line `lineRange` (UTF-16 offsets, with its terminator) is. Finish `continueRecompute` first
    /// when `needsRecompute`, or the answer may be out of date.
    public func lineKind(in lineRange: Range<Int>) -> LineKind {
        guard !lineRange.isEmpty else { return emptyLastLineKind(at: lineRange.lowerBound) }
        var kind = LineKind.plain
        for token in tokenizer.tokens(in: lineRange) {
            switch token.kind {
            case .frontmatter, .frontmatterDelimiter, .frontmatterKey:
                return .frontmatter
            // The lines of a display math block are formula, not text: no list, task or pair command applies.
            case .codeBlock, .codeFence, .codeLanguage, .indentedCode, .mathBlock:
                return .code
            case .tableHeader, .tableDelimiter, .tableRow, .tableSeparator:
                kind = .table
            default:
                break
            }
        }
        return kind
    }
}
