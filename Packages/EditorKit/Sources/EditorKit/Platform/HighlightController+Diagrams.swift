#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The highlighting of diagram sources (docs/03): the text of a diagram file, and the fenced code blocks of a note
/// whose language is `mermaid`, `plantuml`, `dot` / `graphviz` or `markmap`, and the formulas of the note. Colors
/// only; the layout stays that of the base style or of the code block.
extension HighlightController {
    func makeFileModel() -> (any FileTokenModel)? {
        guard isPlainText else { return nil }
        if let codeLanguage { return CodeSyntaxModel(storage.string, language: codeLanguage) }
        guard let diagramLanguage else { return nil }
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

    /// Colors the commands, braces, numbers and comments of the formulas among the tokens of the lines of `range`,
    /// on top of the color of math. The formulas stay math: Markdown has no say in them. `runs` are the styles of
    /// the tokens (ordered): what a formula has around it (the size of a heading, an emphasis) is kept.
    func paintMath(tokens: [Token], runs: [StyleRun], range: Range<Int>) {
        let string = storage.string as NSString
        for token in tokens where token.kind == .math || token.kind == .mathBlock {
            let lower = max(token.range.lowerBound, range.lowerBound)
            let upper = min(token.range.upperBound, range.upperBound)
            guard lower < upper else { continue }
            let units = Array(string.substring(with: NSRange(location: lower, length: upper - lower)).utf16)
            for scanned in MathLineScanner.scan(units, base: lower) {
                let own = TextStyle.style(for: scanned.kind)
                var index = firstRun(runs, endingAfter: scanned.range.lowerBound)
                while index < runs.count, runs[index].range.lowerBound < scanned.range.upperBound {
                    let from = max(runs[index].range.lowerBound, scanned.range.lowerBound)
                    let to = min(runs[index].range.upperBound, scanned.range.upperBound)
                    if from < to {
                        storage.addAttributes(
                            style.attributes(for: runs[index].style.merged(with: own)),
                            range: NSRange(location: from, length: to - from))
                    }
                    index += 1
                }
            }
        }
    }

    private func firstRun(_ runs: [StyleRun], endingAfter offset: Int) -> Int {
        var low = 0
        var high = runs.count
        while low < high {
            let mid = (low + high) / 2
            if runs[mid].range.upperBound > offset { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// Colors the diagram code blocks among the lines of `range`, on top of the styles of the code block.
    func paintDiagramBlocks(tokens: [Token], range: Range<Int>) {
        var handledUntil = range.lowerBound
        for token in tokens where token.kind == .codeBlock && token.range.lowerBound >= handledUntil {
            guard let extent = syntax.codeBlockExtent(containingLineAt: token.range.lowerBound) else { continue }
            handledUntil = extent.lines.upperBound
            guard let language = blockLanguage(of: extent) else { continue }
            for run in blockTokens(of: extent, language: language).runs(in: range) {
                let lower = max(run.range.lowerBound, range.lowerBound)
                let upper = min(run.range.upperBound, range.upperBound)
                guard lower < upper else { continue }
                storage.addAttributes(
                    style.attributes(for: run.style), range: NSRange(location: lower, length: upper - lower))
            }
        }
    }

    private func blockLanguage(of extent: CodeBlockExtent) -> BlockLanguage? {
        guard let range = extent.language else { return nil }
        return BlockLanguage(info: (storage.string as NSString).substring(with: NSRange(range)))
    }

    /// The tokens of a block, scanned once per version of the text: the batches that style a long block share them.
    private func blockTokens(of extent: CodeBlockExtent, language: BlockLanguage) -> DiagramBlockTokens {
        let cached = diagramBlockCache[extent.lines.lowerBound]
        if let cached, cached.lines == extent.lines, cached.language == language { return cached }
        countDiagramBlockScan()
        let scanned = scan(extent, language: language)
        let entry = DiagramBlockTokens(lines: extent.lines, language: language, runs: scanned)
        diagramBlockCache[extent.lines.lowerBound] = entry
        return entry
    }

    /// The styles of the content lines of a code block: the lines that are not fences, after the markers of the
    /// quotes and list items around the block.
    private func scan(_ extent: CodeBlockExtent, language: BlockLanguage) -> [StyleRun] {
        let blockTokens = syntax.tokens(in: extent.lines)
        let fences = blockTokens.filter { $0.kind == .codeFence }.map(\.range.lowerBound)
        let content = blockTokens.filter { line in
            line.kind == .codeBlock && !fences.contains(where: { line.range.contains($0) })
        }
        switch language {
        case .diagram(let diagram):
            return scanDiagram(content, extent: extent, language: diagram)
        case .code(let code):
            return scanCode(content, extent: extent, language: code)
        case .markmap:
            let string = storage.string as NSString
            let lines = content.map {
                MarkmapHighlighter.Line(range: $0.range, text: string.substring(with: $0.nsRange))
            }
            return MarkmapHighlighter.runs(for: lines, in: extent.lines)
        }
    }

    private func scanCode(_ content: [Token], extent: CodeBlockExtent, language: CodeLanguage) -> [StyleRun] {
        let base = extent.lines.lowerBound
        let units = Array((storage.string as NSString).substring(with: NSRange(extent.lines)).utf16)
        let scanner = CodeLineScanner(language: language)
        var result: [StyleRun] = []
        var state = CodeScanState.none
        for line in content {
            let scanned = scanner.scan(
                units, from: line.range.lowerBound - base, to: line.range.upperBound - base, state: state, base: base)
            result.append(
                contentsOf: scanned.tokens.map {
                    StyleRun(range: $0.range, style: TextStyle.style(for: $0.kind))
                })
            state = scanned.state
        }
        return result
    }

    private func scanDiagram(_ content: [Token], extent: CodeBlockExtent, language: DiagramLanguage) -> [StyleRun] {
        let base = extent.lines.lowerBound
        let units = Array((storage.string as NSString).substring(with: NSRange(extent.lines)).utf16)
        let scanner = DiagramLineScanner(language: language)
        var result: [StyleRun] = []
        var inComment = false
        for line in content {
            let scanned = scanner.scan(
                units, from: line.range.lowerBound - base, to: line.range.upperBound - base, inComment: inComment,
                base: base)
            result.append(
                contentsOf: scanned.tokens.map {
                    StyleRun(range: $0.range, style: TextStyle.style(for: $0.kind))
                })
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
    /// for that is not styled at once: `dirtyFrom` says where the slices have to start again. A `markmap` block is
    /// always styled again from its start: Markdown depends on the lines after an edit too.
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
            let language = blockLanguage(of: extent)
            guard touchesFence || language != nil else { continue }
            // Markdown depends on the lines after an edit too (a frontmatter that closes, a setext underline): the
            // whole block of a markmap is styled again, not only what follows the edit.
            let fromStart = touchesFence || language == .markmap
            let lower = fromStart ? extent.lines.lowerBound : range.lowerBound
            let upper = max(range.upperBound, extent.lines.upperBound)
            if extent.lines.count <= Self.widenLimit {
                range = min(range.lowerBound, lower)..<upper
            } else {
                dirtyFrom = min(dirtyFrom ?? Int.max, fromStart ? extent.lines.lowerBound : update.range.upperBound)
            }
        }
        let tokens = range == update.range ? update.tokens : syntax.tokens(in: range)
        return WidenedUpdate(tokens: tokens, range: range, dirtyFrom: dirtyFrom)
    }

    /// Blocks up to this many UTF-16 units are styled again at once when an edit touches them.
    static var widenLimit: Int { 100_000 }
}

/// The styles of one highlighted code block, by offsets of the note (see `HighlightController`).
struct DiagramBlockTokens {
    var lines: Range<Int>
    var language: BlockLanguage
    /// Ordered, none overlaps another.
    var runs: [StyleRun]

    /// The runs that intersect `range`.
    func runs(in range: Range<Int>) -> ArraySlice<StyleRun> {
        var low = 0
        var high = runs.count
        while low < high {
            let mid = (low + high) / 2
            if runs[mid].range.upperBound > range.lowerBound { high = mid } else { low = mid + 1 }
        }
        var end = low
        while end < runs.count, runs[end].range.lowerBound < range.upperBound { end += 1 }
        return runs[low..<end]
    }
}
#endif
