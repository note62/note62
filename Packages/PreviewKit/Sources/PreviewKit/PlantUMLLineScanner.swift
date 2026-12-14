import Foundation

/// Walks the lines of a PlantUML source and tells which `!include` lines are real. PlantUML ignores a line inside a
/// block comment, and a line in a branch that is not taken (`!if`, `!ifdef`, `!ifndef`) is skipped without being
/// read. The host cannot evaluate the conditions, so it treats an `!include` below any of them as conditional: when
/// it cannot be answered, the engine is told to fail only if the branch is taken.
///
/// The engine reads comments by lines, not by characters (`Fixtures/Conformance/plantuml-includes.json` is the table
/// of what the bundled engine does, checked in `Web/test`): a block comment starts on a line that begins with `/'`
/// and runs to a line that ends with `'/`. A `/'` or a `'/` anywhere else (in a string, after code, before text) is
/// nothing, so a quote never has to be tracked. A line that begins with `/'` and holds `'/` too is closed at once.
///
/// The body of a `!procedure`, a `!function` or a `!definelong` is stored by the engine and runs only when it is
/// called, so an `!include` in it is conditional like one in a branch: the first `!endprocedure`, `!endfunction` or
/// `!enddefinelong` ends the body (definitions do not nest), a `!function` with its `!return` on the line has no
/// body. The body of a loop (`!while … !endwhile`, `!foreach … !endfor`) may run any number of times, none included,
/// so it is conditional too; loops nest and count like branches (`Fixtures/Conformance/plantuml-includes.json` holds
/// a case for each directive that the engine knows and that decides whether a line runs).
struct PlantUMLLineScanner {
    enum Kind {
        /// Inside a block comment.
        case comment
        case include(PlantUMLIncludeDirective, isConditional: Bool)
        case other
    }

    private var isInComment = false
    private var depth = 0
    private var isInDefinition = false

    mutating func scan(_ line: Substring) -> Kind {
        let trimmed = PlantUMLIncludeDirective.key(of: line)
        if isInComment {
            if trimmed.hasSuffix("'/") { isInComment = false }
            return .comment
        }
        if trimmed.hasPrefix("/'") {
            // `/'/` closes itself: the closing mark may share the slash with the opening one
            if trimmed.dropFirst().contains("'/") { return .other }
            isInComment = true
            return .comment
        }
        if isInDefinition {
            if ["!endprocedure", "!endfunction", "!enddefinelong"].contains(where: trimmed.hasPrefix) {
                isInDefinition = false
            } else if let directive = PlantUMLIncludeDirective.parse(line) {
                return .include(directive, isConditional: true)
            }
            return .other
        }
        if Self.opensDefinition(trimmed) {
            isInDefinition = true
        } else if trimmed.hasPrefix("!endif") || trimmed.hasPrefix("!endwhile") || trimmed.hasPrefix("!endfor") {
            depth = max(0, depth - 1)
        } else if Self.opensBranch(trimmed) || Self.opensLoop(trimmed) {
            depth += 1
        } else if let directive = PlantUMLIncludeDirective.parse(line) {
            return .include(directive, isConditional: depth > 0)
        }
        return .other
    }

    private static func opensDefinition(_ line: String) -> Bool {
        var rest = Substring(line)
        guard rest.hasPrefix("!") else { return false }
        rest = rest.dropFirst()
        if rest.hasPrefix("unquoted") {
            rest = rest.dropFirst("unquoted".count).drop { $0 == " " || $0 == "\t" }
        }
        if rest.hasPrefix("definelong") { return true }
        for keyword in ["procedure", "function"] where rest.hasPrefix(keyword) {
            let next = rest.dropFirst(keyword.count).first
            guard next == nil || next == " " || next == "\t" else { return false }
            return keyword == "procedure" || !rest.contains("!return")
        }
        return false
    }

    private static func opensLoop(_ line: String) -> Bool {
        for keyword in ["!while", "!foreach"] where line.hasPrefix(keyword) {
            let next = line.dropFirst(keyword.count).first
            return next == nil || next == " " || next == "\t" || next == "("
        }
        return false
    }

    private static func opensBranch(_ line: String) -> Bool {
        if line.hasPrefix("!ifdef") || line.hasPrefix("!ifndef") { return true }
        guard line.hasPrefix("!if") else { return false }
        let next = line.dropFirst(3).first
        return next == nil || next == " " || next == "\t" || next == "("
    }
}
