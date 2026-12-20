#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

extension HighlightController {
    /// Gives a line with a letter written right to left the direction of its words (`LineDirection`): its base
    /// writing direction and alignment, with the hanging indent it has. Every other line keeps the paragraph style
    /// `paint` gave it, so a note without such a letter is laid out as it always was.
    func paintDirections(tokens: [Token], range: Range<Int>, hanging: [HangingIndent]) {
        let string = storage.string as NSString
        guard
            TextDirection.hasRightToLeftLetter(
                string.substring(with: NSRange(location: range.lowerBound, length: range.count)))
        else { return }
        var columns: [Int: Int] = [:]
        for item in hanging where item.columns > 0 { columns[item.lineStart] = item.columns }
        var location = range.lowerBound
        // the first token that can still reach the current line (the tokens come ordered by start)
        var first = 0
        while location < range.upperBound {
            let line = string.lineRange(for: NSRange(location: location, length: 0))
            let end = NSMaxRange(line)
            guard end > location else { break }
            while first < tokens.count, tokens[first].range.upperBound <= line.location { first += 1 }
            let near = tokens[first...].prefix { $0.range.lowerBound < end }.filter {
                $0.range.overlaps(line.location..<end)
            }
            if let direction = LineDirection.direction(of: line, in: string, tokens: near) {
                let paragraph = style.paragraphStyle(columns: columns[line.location] ?? 0, direction: direction)
                storage.addAttribute(.paragraphStyle, value: paragraph, range: line)
            }
            location = end
        }
    }
}
#endif
