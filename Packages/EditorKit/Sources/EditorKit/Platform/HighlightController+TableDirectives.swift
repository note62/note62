#if canImport(AppKit) || canImport(UIKit)
import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The directive lines of a table (docs/22, "Editor"): the name of the column in grey at the end of the line
/// (drawn by `ChipLayoutFragment`, never part of the text) and the items that are not used, underlined with the
/// reason. The rules are those of the preview (`TableDirectiveLine`).
extension HighlightController {
    /// Sets the marks of the directive lines of the blocks that touch `range`; what was there is replaced.
    func paintTableDirectives(in range: Range<Int>) {
        guard !isPlainText, !syntax.needsRecompute else { return }
        let text = storage.string as NSString
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        let isCode: (Int) -> Bool = { self.syntax.lineKind(in: $0..<($0 + 1)) == .code }
        let blocks = TableDirectiveBlock.blocks(
            in: text, overlapping: nsRange, isCode: isCode, embedHeader: embeddedTableHeader)
        for block in blocks { mark(block, in: text) }
    }

    /// Marks the `#` lines of the CSV file again (and takes the marks off what the file no longer has there).
    /// `delta` is the change of the length of the text that the edit made: the marks shifted with the text.
    func repaintCSVDirectives(delta: Int = 0) {
        let text = storage.string as NSString
        let block = isCSV ? TableDirectiveBlock.csv(in: text) : nil
        let shifted = max(csvDirectiveEnd, csvDirectiveEnd + delta)
        let end = min(max(shifted, block.map { NSMaxRange($0.range) } ?? 0), storage.length)
        if end > 0 { clearTableMarks(in: NSRange(location: 0, length: end)) }
        csvDirectiveEnd = block.map { NSMaxRange($0.range) } ?? 0
        if let block { mark(block, in: text) }
    }

    private func clearTableMarks(in range: NSRange) {
        for key in [NSAttributedString.Key.editorTableHint, .underlineStyle, .underlineColor] {
            storage.removeAttribute(key, range: range)
        }
        #if canImport(AppKit)
        storage.removeAttribute(.toolTip, range: range)
        #endif
    }

    private func mark(_ block: TableDirectiveBlock, in text: NSString) {
        for line in block.lines where NSMaxRange(line.range) <= storage.length {
            let whole = line.range
            for key in [NSAttributedString.Key.editorTableHint, .underlineStyle, .underlineColor] {
                storage.removeAttribute(key, range: whole)
            }
            #if canImport(AppKit)
            storage.removeAttribute(.toolTip, range: whole)
            #endif
            guard block.isActive, whole.length > 0 else { continue }
            if let hint = Self.hintText(line.hint) {
                storage.addAttribute(.editorTableHint, value: hint, range: whole)
            }
            let content = text.substring(with: whole)
            for item in TableDirectiveLine.analyze(content) {
                guard let problem = item.problem else { continue }
                let range = NSRange(location: whole.location + item.range.location, length: item.range.length)
                storage.addAttributes(
                    [
                        .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                        .underlineColor: style.stateColor(.stateWarning),
                    ], range: range)
                #if canImport(AppKit)
                storage.addAttribute(.toolTip, value: Self.reason(problem), range: range)
                #endif
            }
        }
    }

    static func hintText(_ hint: TableDirectiveBlock.Hint) -> String? {
        switch hint {
        case .column(let name): return name.isEmpty ? nil : "←  " + name
        case .missing: return "←  " + String(localized: "table.directive.missingColumn", bundle: .module)
        case .none: return nil
        }
    }

    static func reason(_ problem: TableDirectiveProblem) -> String {
        switch problem {
        case .unknown: return String(localized: "table.directive.unknown", bundle: .module)
        case .invalidArgument: return String(localized: "table.directive.invalid", bundle: .module)
        case .duplicate: return String(localized: "table.directive.duplicate", bundle: .module)
        case .unusable: return String(localized: "table.directive.unusable", bundle: .module)
        }
    }
}
#endif
