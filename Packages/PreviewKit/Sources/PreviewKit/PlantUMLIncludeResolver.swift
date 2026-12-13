import Foundation

/// What the host found for a file that a diagram includes.
public enum PlantUMLIncludeFile: Sendable, Equatable {
    case text(String)
    case notFound
    /// The file lies in a locked folder and the notes are locked now.
    case locked
    case tooLarge
    case unreadable
}

/// What the page needs to draw a diagram that includes other files: the whole text that stands in place of the
/// `!include` line, or the explanation of why it cannot.
public struct PreviewDiagramInclude: Sendable, Equatable {
    public var text: String?
    public var error: String?

    public init(text: String) { self.text = text }
    public init(error: String) { self.error = error }

    var json: [String: Any] {
        if let error { return ["error": error] }
        return ["text": text ?? ""]
    }
}

/// An `!include` line of a PlantUML source (`!include`, `!includeurl`, `!include_once`, `!include_many`,
/// `!includesub`).
struct PlantUMLIncludeDirective: Equatable {
    var argument: String
    var isSub: Bool

    /// The key of the line in `PreviewEnvironment.diagramIncludes`: the line without surrounding white space (the
    /// page computes the same).
    static func key(of line: Substring) -> String { line.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func parse(_ line: Substring) -> Self? {
        let trimmed = key(of: line)
        guard trimmed.hasPrefix("!include") else { return nil }
        var rest = trimmed.dropFirst("!include".count)
        var isSub = false
        for suffix in ["url", "_once", "_many", "sub"] where rest.hasPrefix(suffix) {
            rest = rest.dropFirst(suffix.count)
            isSub = suffix == "sub"
            break
        }
        guard let first = rest.first, first == " " || first == "\t" else { return nil }
        let argument = rest.trimmingCharacters(in: .whitespaces)
        return argument.isEmpty ? nil : Self(argument: argument, isSub: isSub)
    }
}

/// Answers the `!include` lines of PlantUML diagrams without a file system or a network in the page (docs/04). The
/// engine of the page has neither (`@plantuml/core` reads only what the host hands it), so the host expands the lines
/// itself: the page replaces every `!include` line of a diagram by the text found here.
///
/// - `!include <C4/C4_Container>` and the well-known addresses of C4-PlantUML on GitHub come from the copy of the
///   library that the app carries; nothing is fetched. Another address is an error shown in the diagram.
/// - Any other argument is a file of the vault, relative to the note (or the diagram file) and, when it is not
///   found there, to the root of the vault. A path that leaves the vault, an absolute one and one into a hidden
///   folder are refused. Includes nest, up to ``maxDepth`` levels, a file that includes itself is an error.
public struct PlantUMLIncludeResolver: Sendable {
    public typealias Reader = @Sendable (_ vaultPath: String) -> PlantUMLIncludeFile

    /// The deepest nesting of includes.
    public static let maxDepth = 8
    /// The largest file that is read (the reader enforces it, the resolver checks it again).
    public static let maxFileBytes = 256 * 1024
    /// The most text one `!include` line may expand to.
    public static let maxExpandedBytes = 1_000_000

    private let reader: Reader

    /// - Parameter reader: reads a file of the vault by its path (relative to the root of the vault).
    public init(reader: @escaping Reader) { self.reader = reader }

    /// Whether `text` can hold an `!include` line at all (a cheap test before anything is read).
    public static func mayContainInclude(_ text: String) -> Bool { text.contains("!include") }

    /// The result for every distinct `!include` line of `text`, by the line (``PlantUMLIncludeDirective/key(of:)``).
    /// `notePath` is the vault path of the note or the diagram file that holds the text.
    public func resolve(in text: String, from notePath: String) -> [String: PreviewDiagramInclude] {
        guard Self.mayContainInclude(text) else { return [:] }
        let directory = Self.directory(of: notePath)
        var results: [String: PreviewDiagramInclude] = [:]
        for line in Self.lines(of: text) {
            guard let directive = PlantUMLIncludeDirective.parse(line) else { continue }
            let key = PlantUMLIncludeDirective.key(of: line)
            if results[key] != nil { continue }
            var state = State()
            do {
                results[key] = PreviewDiagramInclude(
                    text: try expand(directive, scope: .vault(directory), stack: [], state: &state))
            } catch let failure as PlantUMLIncludeFailure {
                results[key] = PreviewDiagramInclude(error: failure.message)
            } catch {
                results[key] = PreviewDiagramInclude(
                    error: PlantUMLIncludeFailure.unreadable(directive.argument).message)
            }
        }
        return results
    }

    // MARK: Expansion

    /// Where relative names are looked up: in the vault (the folder of the including file) or in the library.
    private enum Scope {
        case vault([String])
        case library
    }

    private struct State {
        var produced = 0
    }

    static func lines(of text: String) -> [Substring] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
    }

    static func directory(of path: String) -> [String] {
        Array(path.split(separator: "/").dropLast().map(String.init))
    }

    private func expand(
        _ directive: PlantUMLIncludeDirective, scope: Scope, stack: [String], state: inout State
    ) throws -> String {
        let argument = directive.argument
        guard stack.count < Self.maxDepth else { throw PlantUMLIncludeFailure.tooDeep }
        if directive.isSub || (!argument.hasPrefix("<") && !argument.contains("://") && argument.contains("!")) {
            throw PlantUMLIncludeFailure.unsupported(argument)
        }
        if let name = libraryName(for: argument, scope: scope) {
            return try expandLibrary(name, stack: stack, state: &state)
        }
        if case .library = scope { throw PlantUMLIncludeFailure.libraryMissing(argument) }
        if argument.hasPrefix("<") { throw PlantUMLIncludeFailure.libraryMissing(argument) }
        if Self.isAddress(argument) { throw PlantUMLIncludeFailure.remote(argument) }
        guard case .vault(let directory) = scope else { throw PlantUMLIncludeFailure.libraryMissing(argument) }
        return try expandVaultFile(argument, directory: directory, stack: stack, state: &state)
    }

    /// The library file an argument stands for (`<C4/C4_Container>`, a well-known address, and inside the library
    /// also `./C4_Context.puml`), `nil` when it stands for none.
    private func libraryName(for argument: String, scope: Scope) -> String? {
        if argument.hasPrefix("<"), argument.hasSuffix(">"), argument.hasPrefix("<C4/") {
            return PlantUMLIncludeLibrary.fileName(from: String(argument.dropFirst(4).dropLast()))
        }
        if let name = PlantUMLIncludeLibrary.fileName(fromAddress: argument) { return name }
        if case .library = scope { return PlantUMLIncludeLibrary.fileName(from: argument) }
        return nil
    }

    private static func isAddress(_ argument: String) -> Bool {
        guard let range = argument.range(of: "://") else { return false }
        let scheme = argument[argument.startIndex..<range.lowerBound]
        return !scheme.isEmpty && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) }
    }

    private func expandLibrary(_ name: String, stack: [String], state: inout State) throws -> String {
        let id = "library:" + name
        if stack.contains(id) { throw PlantUMLIncludeFailure.cycle(name) }
        guard let text = PlantUMLIncludeLibrary.source(of: name) else {
            throw PlantUMLIncludeFailure.libraryMissing(name)
        }
        return try expandText(text, scope: .library, stack: stack + [id], state: &state)
    }

    private func expandVaultFile(
        _ argument: String, directory: [String], stack: [String], state: inout State
    ) throws -> String {
        let candidates = try Self.candidates(for: argument, from: directory)
        for path in candidates {
            switch reader(path) {
            case .notFound:
                continue
            case .locked:
                throw PlantUMLIncludeFailure.locked(path)
            case .tooLarge:
                throw PlantUMLIncludeFailure.tooLarge(path)
            case .unreadable:
                throw PlantUMLIncludeFailure.unreadable(path)
            case .text(let text):
                let id = "vault:" + path
                if stack.contains(id) { throw PlantUMLIncludeFailure.cycle(path) }
                if text.utf8.count > Self.maxFileBytes { throw PlantUMLIncludeFailure.tooLarge(path) }
                let folder = Array(path.split(separator: "/").dropLast().map(String.init))
                return try expandText(text, scope: .vault(folder), stack: stack + [id], state: &state)
            }
        }
        throw PlantUMLIncludeFailure.notFound(argument)
    }

    /// The vault paths a name can mean, the first relative to the including file, then relative to the root of the
    /// vault. Refuses absolute paths, a path above the root and a hidden folder or file (`.note62`, `.git`).
    static func candidates(for argument: String, from directory: [String]) throws -> [String] {
        let forbidden =
            argument.hasPrefix("/") || argument.hasPrefix("~") || argument.contains("\\")
            || argument.unicodeScalars.contains { $0.value < 0x20 }
        if forbidden { throw PlantUMLIncludeFailure.outsideVault(argument) }
        var found: [String] = []
        for base in [directory, []] {
            guard let parts = join(argument, to: base), !parts.isEmpty else { continue }
            let path = parts.joined(separator: "/")
            if !found.contains(path) { found.append(path) }
        }
        if found.isEmpty { throw PlantUMLIncludeFailure.outsideVault(argument) }
        return found
    }

    private static func join(_ argument: String, to base: [String]) -> [String]? {
        var parts = base
        for piece in argument.split(separator: "/", omittingEmptySubsequences: true) {
            switch piece {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                if piece.hasPrefix(".") { return nil }
                parts.append(String(piece))
            }
        }
        return parts
    }

    /// Replaces every `!include` line of `text` by what it stands for.
    private func expandText(_ text: String, scope: Scope, stack: [String], state: inout State) throws -> String {
        state.produced += text.utf8.count
        if state.produced > Self.maxExpandedBytes { throw PlantUMLIncludeFailure.tooLarge(stack.last ?? "") }
        let lines = Self.lines(of: text)
        var output: [Substring] = []
        var index = 0
        while index < lines.count {
            if case .library = scope, let (directive, consumed) = Self.relativeIncludeConstruct(lines, at: index) {
                output.append(Substring(try expand(directive, scope: scope, stack: stack, state: &state)))
                index += consumed
                continue
            }
            if let directive = PlantUMLIncludeDirective.parse(lines[index]) {
                output.append(Substring(try expand(directive, scope: scope, stack: stack, state: &state)))
            } else {
                output.append(lines[index])
            }
            index += 1
        }
        return output.joined(separator: "\n")
    }

    /// The files of C4-PlantUML include each other like this, to be run from a checkout or from GitHub:
    ///
    ///     !if %variable_exists("RELATIVE_INCLUDE")
    ///       !include ./C4_Context.puml
    ///     !else
    ///       !include https://raw.githubusercontent.com/…/C4_Context.puml
    ///     !endif
    ///
    /// Both branches are the same file here, and the condition is false at run time, so the construct is replaced by the
    /// first include (otherwise every level would hold its file twice). Returns the include and the lines it uses.
    private static func relativeIncludeConstruct(
        _ lines: [Substring], at index: Int
    ) -> (PlantUMLIncludeDirective, Int)? {
        guard index + 4 < lines.count,
            key(lines[index]) == #"!if %variable_exists("RELATIVE_INCLUDE")"#,
            let first = PlantUMLIncludeDirective.parse(lines[index + 1]),
            key(lines[index + 2]) == "!else",
            PlantUMLIncludeDirective.parse(lines[index + 3]) != nil,
            key(lines[index + 4]) == "!endif"
        else { return nil }
        return (first, 5)
    }

    private static func key(_ line: Substring) -> String { PlantUMLIncludeDirective.key(of: line) }
}
