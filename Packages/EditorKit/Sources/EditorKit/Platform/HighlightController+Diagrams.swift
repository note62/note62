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
            for diagramToken in blockTokens(of: extent, language: language).tokens(in: range) {
                apply(diagramToken, within: range)
            }
        }
    }

    private func diagramLanguage(of extent: CodeBlockExtent) -> DiagramLanguage? {
        guard let range = extent.language else { return nil }
        return DiagramLanguage(info: (storage.string as NSString).substring(with: NSRange(range)))
    }

    /// The tokens of a block, scanned once per version of the text: the batches that style a long block share them.
    private func blockTokens(of extent: CodeBlockExtent, language: DiagramLanguage) -> DiagramBlockTokens {
        let cached = diagramBlockCache[extent.lines.lowerBound]
        if let cached, cached.lines == extent.lines, cached.language == language { return cached }
        countDiagramBlockScan()
        let scanned = scan(extent, language: language)
        let entry = DiagramBlockTokens(lines: extent.lines, language: language, tokens: scanned)
        diagramBlockCache[extent.lines.lowerBound] = entry
        return entry
    }

    /// The tokens of the content lines of a code block: the lines that are not fences, after the markers of the
    /// quotes and list items around the block.
    private func scan(_ extent: CodeBlockExtent, language: DiagramLanguage) -> [DiagramToken] {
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

    /// What a rescanned range of the note grows to for the diagram blocks it touches (see
    /// ``widenedForDiagramBlocks(_:)``).
    struct WidenedUpdate {
        var tokens: [Token]
        var range: Range<Int>
        /// The styled part of the note ends here: the rest is styled again in slices.
        var dirtyFrom: Int?
    }

    /// An edit in a diagram block can change the lines after it (a block comment that opens or closes), and one in
    /// the opening fence (the language word changed or deleted) the whole block, not only the lines the tokenizer
    /// rescanned: the update grows to the end of the block (and to its start for the fence). A block too long
    /// for that is not styled at once: `dirtyFrom` says where the slices have to start again.
    func widenedForDiagramBlocks(_ update: MarkdownTokenizer.Update) -> WidenedUpdate {
        var range = update.range
        var dirtyFrom: Int?
        var handledUntil = update.range.lowerBound
        for token in update.tokens where token.kind == .codeBlock && token.range.lowerBound >= handledUntil {
            guard let extent = syntax.codeBlockExtent(containingLineAt: token.range.lowerBound) else { continue }
            handledUntil = extent.lines.upperBound
            let touchesFence = update.tokens.contains {
                ($0.kind == .codeFence || $0.kind == .codeLanguage) && extent.lines.contains($0.range.lowerBound)
            }
            guard touchesFence || diagramLanguage(of: extent) != nil else { continue }
            let lower = touchesFence ? extent.lines.lowerBound : range.lowerBound
            let upper = max(range.upperBound, extent.lines.upperBound)
            if extent.lines.count <= Self.widenLimit {
                range = min(range.lowerBound, lower)..<upper
            } else {
                dirtyFrom = min(dirtyFrom ?? Int.max, touchesFence ? extent.lines.lowerBound : update.range.upperBound)
            }
        }
        let tokens = range == update.range ? update.tokens : syntax.tokens(in: range)
        return WidenedUpdate(tokens: tokens, range: range, dirtyFrom: dirtyFrom)
    }

    /// Blocks up to this many UTF-16 units are styled again at once when an edit touches them.
    static var widenLimit: Int { 100_000 }
}

/// The tokens of one diagram code block, by offsets of the note (see `HighlightController`).
struct DiagramBlockTokens {
    var lines: Range<Int>
    var language: DiagramLanguage
    /// Ordered, none crosses a line.
    var tokens: [DiagramToken]

    /// The tokens that intersect `range`.
    func tokens(in range: Range<Int>) -> ArraySlice<DiagramToken> {
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if tokens[mid].range.upperBound > range.lowerBound { high = mid } else { low = mid + 1 }
        }
        var end = low
        while end < tokens.count, tokens[end].range.lowerBound < range.upperBound { end += 1 }
        return tokens[low..<end]
    }
}
#endif
