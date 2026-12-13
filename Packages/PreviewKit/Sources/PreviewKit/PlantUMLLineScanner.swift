import Foundation

/// Walks the lines of a PlantUML source and tells which `!include` lines are real. PlantUML ignores a line inside a
/// block comment (`/' … '/`), and a line in a branch that is not taken (`!if`, `!ifdef`, `!ifndef`) is skipped
/// without being read. The host cannot evaluate the conditions, so it treats an `!include` below any of them as
/// conditional: when it cannot be answered, the engine is told to fail only if the branch is taken.
struct PlantUMLLineScanner {
    enum Kind {
        /// Inside a block comment.
        case comment
        case include(PlantUMLIncludeDirective, isConditional: Bool)
        case other
    }

    private var isInComment = false
    private var depth = 0

    mutating func scan(_ line: Substring) -> Kind {
        let trimmed = PlantUMLIncludeDirective.key(of: line)
        let wasInComment = isInComment
        if wasInComment || !trimmed.hasPrefix("'") { trackComments(in: trimmed) }
        if wasInComment { return .comment }
        if trimmed.hasPrefix("!endif") {
            depth = max(0, depth - 1)
        } else if Self.opensBranch(trimmed) {
            depth += 1
        } else if let directive = PlantUMLIncludeDirective.parse(line) {
            return .include(directive, isConditional: depth > 0)
        }
        return .other
    }

    private static func opensBranch(_ line: String) -> Bool {
        if line.hasPrefix("!ifdef") || line.hasPrefix("!ifndef") { return true }
        guard line.hasPrefix("!if") else { return false }
        let next = line.dropFirst(3).first
        return next == nil || next == " " || next == "\t" || next == "("
    }

    private mutating func trackComments(in line: String) {
        var rest = line[...]
        while true {
            let marker = isInComment ? "'/" : "/'"
            guard let range = rest.range(of: marker) else { return }
            isInComment.toggle()
            rest = rest[range.upperBound...]
        }
    }
}
