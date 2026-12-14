#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The highlighting of diagram sources (docs/03): the text of a diagram file, and the fenced code blocks of a note
/// whose language is `mermaid`, `plantuml` or `dot` / `graphviz`. Colors only; the layout stays that of the
/// base style or of the code block.
extension HighlightController {
    func makeFileModel() -> DiagramSyntaxModel? {
        guard isPlainText, let diagramLanguage else { return nil }
        return DiagramSyntaxModel(storage.string, language: diagramLanguage)
    }

    /// Styles whole lines of a diagram file.
    func paintDiagramFile(_ range: Range<Int>) {
        storage.setAttributes(style.baseAttributes, range: NSRange(location: range.lowerBound, length: range.count))
        guard let fileModel else { return }
        for token in fileModel.tokens(in: range) { apply(token, within: range) }
    }

    private func apply(_ token: DiagramToken, within range: Range<Int>) {
        // The tokens of a whole block come for a part of it: check the overlap before making a range of it.
        let lower = max(token.range.lowerBound, range.lowerBound)
        let upper = min(token.range.upperBound, range.upperBound)
        guard lower < upper else { return }
        let attributes = style.attributes(for: TextStyle.style(for: token.kind))
        storage.addAttributes(attributes, range: NSRange(location: lower, length: upper - lower))
    }

    /// Colors the diagram code blocks among the lines of `range`, on top of the styles of the code block.
    func paintDiagramBlocks(tokens: [Token], range: Range<Int>) {
        var handledUntil = range.lowerBound
        for token in tokens where token.kind == .codeBlock && token.range.lowerBound >= handledUntil {
            guard let extent = syntax.codeBlockExtent(containingLineAt: token.range.lowerBound) else { continue }
            handledUntil = extent.lines.upperBound
            guard let language = diagramLanguage(of: extent) else { continue }
            for diagramToken in diagramTokens(of: extent, language: language) { apply(diagramToken, within: range) }
        }
    }

    private func diagramLanguage(of extent: CodeBlockExtent) -> DiagramLanguage? {
        guard let range = extent.language else { return nil }
        return DiagramLanguage(info: (storage.string as NSString).substring(with: NSRange(range)))
    }

    /// The tokens of the content lines of a code block: the lines that are not fences, after the markers of the
    /// quotes and list items around the block.
    private func diagramTokens(
        of extent: CodeBlockExtent, language: DiagramLanguage
    ) -> [DiagramToken] {
        let blockTokens = syntax.tokens(in: extent.lines)
        let fences = blockTokens.filter { $0.kind == .codeFence }.map(\.range.lowerBound)
        let base = extent.lines.lowerBound
        let units = Array((storage.string as NSString).substring(with: NSRange(extent.lines)).utf16)
        let scanner = DiagramLineScanner(language: language)
        var result: [DiagramToken] = []
        var inComment = false
        for line in blockTokens where line.kind == .codeBlock {
            if fences.contains(where: { line.range.contains($0) }) { continue }
            let scanned = scanner.scan(
                units, from: line.range.lowerBound - base, to: line.range.upperBound - base, inComment: inComment,
                base: base)
            result.append(contentsOf: scanned.tokens)
            inComment = scanned.continues
        }
        return result
    }

    /// An edit of the language word of an opening fence (or its removal) changes the lines of the whole block, not only the ones
    /// the tokenizer rescanned: the update grows to the block (not for a very long one).
    func widenedForCodeLanguage(_ update: MarkdownTokenizer.Update) -> (tokens: [Token], range: Range<Int>) {
        // The language word, or the fence alone when the word was deleted: either changes the whole block.
        guard let fence = update.tokens.first(where: { $0.kind == .codeLanguage || $0.kind == .codeFence }),
            let extent = syntax.codeBlockExtent(containingLineAt: fence.range.lowerBound),
            extent.lines.upperBound > update.range.upperBound, extent.lines.count <= 100_000
        else { return (update.tokens, update.range) }
        let lower = min(update.range.lowerBound, extent.lines.lowerBound)
        let range = lower..<max(update.range.upperBound, extent.lines.upperBound)
        return (syntax.tokens(in: range), range)
    }
}
#endif
