import Foundation

/// A diagram source file in the vault (docs/05): Mermaid (`.mermaid`, `.mmd`) or PlantUML (`.puml`, `.plantuml`).
/// It is plain text that the app edits and draws as one diagram. It is not a note: nothing is indexed from it
/// (no tags, properties, links or tasks), and for renaming, moving and the trash it is a file like any other.
public enum DiagramFile: String, Sendable, Hashable, CaseIterable {
    case mermaid
    case plantuml

    /// The extensions of the files of this language (lowercase, without the dot).
    public var fileExtensions: [String] {
        switch self {
        case .mermaid: ["mermaid", "mmd"]
        case .plantuml: ["puml", "plantuml"]
        }
    }

    /// The extension a new file of this language gets.
    public var defaultExtension: String {
        switch self {
        case .mermaid: "mermaid"
        case .plantuml: "puml"
        }
    }

    /// The text of a new file: the smallest diagram that is drawn.
    public var skeleton: String {
        switch self {
        case .mermaid: "flowchart TD\n    A[Start] --> B[End]\n"
        case .plantuml: "@startuml\nAlice -> Bob : Hello\n@enduml\n"
        }
    }

    /// The info string of the code block that draws this language (`mermaid`, `plantuml`).
    public var fenceLanguage: String { rawValue }

    /// All the extensions of diagram files.
    public static let allExtensions: Set<String> = Set(allCases.flatMap(\.fileExtensions))

    /// The language of a file name or a vault path, `nil` when it is not a diagram file. Case does not matter;
    /// `.puml` alone (a hidden file without a name) and a name that ends with a dot are not diagrams.
    public init?(fileName: String) {
        let name = (fileName as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        guard !(name as NSString).deletingPathExtension.isEmpty,
            let language = Self.allCases.first(where: { $0.fileExtensions.contains(ext) })
        else { return nil }
        self = language
    }

    /// Whether `fileName` (or a path) is a diagram file.
    public static func isDiagram(_ fileName: String) -> Bool { Self(fileName: fileName) != nil }

    /// The suffix of the path under which the preview knows a diagram file that a note embeds. The page renders what
    /// `![[…]]` points to as an embedded note when its path ends with `.md`, so the host hands it the diagram as the
    /// text of a note at this path (the code block of the diagram) and maps the path back when a link is clicked.
    static let embedSuffix = ".n62diagram.md"

    /// The path the page gets for the diagram file at `path` (see ``embedSuffix``).
    public static func embedPath(for path: String) -> String { path + embedSuffix }

    /// The path of the diagram file for a path of the page, `nil` when it is not an ``embedPath(for:)``.
    public static func filePath(fromEmbedPath path: String) -> String? {
        guard path.hasSuffix(embedSuffix), path.count > embedSuffix.count else { return nil }
        return String(path.dropLast(embedSuffix.count))
    }

    /// The text that makes the preview of a note draw `source` as one diagram: a fenced code block of the language,
    /// the same block that a note holds, so the same renderer (and its message for a source that is not valid) is
    /// used. The fence is longer than any run of backticks inside the source, so nothing in it can end the block.
    public func previewMarkdown(for source: String) -> String {
        Self.fencedBlock(language: fenceLanguage, source: source)
    }

    /// A fenced code block of `language` around `source` (also the preview of a data file, see ``DataFile``).
    static func fencedBlock(language: String, source: String) -> String {
        var longest = 0
        var run = 0
        for character in source {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let body = source.hasSuffix("\n") || source.isEmpty ? source : source + "\n"
        return "\(fence)\(language)\n\(body)\(fence)\n"
    }
}
