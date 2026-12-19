import Foundation

/// A data file in the vault (docs/05, #832): JSON (`.json`), YAML (`.yaml`, `.yml`) or XML (`.xml`). It is plain text that the app
/// edits as code and shows with the colors of its language. It is not a note: nothing is indexed from it (no tags,
/// properties, links or tasks), and for renaming, moving and the trash it is a file like any other.
public enum DataFile: String, Sendable, Hashable, CaseIterable {
    case json
    case yaml
    case xml

    /// The extensions of the files of this language (lowercase, without the dot).
    public var fileExtensions: [String] {
        switch self {
        case .json: ["json"]
        case .yaml: ["yaml", "yml"]
        case .xml: ["xml"]
        }
    }

    /// The name of the format as the status bar shows it.
    public var formatName: String {
        switch self {
        case .json: "JSON"
        case .yaml: "YAML"
        case .xml: "XML"
        }
    }

    /// The info string of the code block that shows this language (`json`, `yaml`).
    public var fenceLanguage: String { rawValue }

    /// All the extensions of data files.
    public static let allExtensions: Set<String> = Set(allCases.flatMap(\.fileExtensions))

    /// The language of a file name or a vault path, `nil` when it is not a data file. Case does not matter; `.json`
    /// alone (a hidden file without a name) and a name that ends with a dot are not data files.
    public init?(fileName: String) {
        let name = (fileName as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        guard !(name as NSString).deletingPathExtension.isEmpty,
            let language = Self.allCases.first(where: { $0.fileExtensions.contains(ext) })
        else { return nil }
        self = language
    }

    /// Whether `fileName` (or a path) is a data file.
    public static func isDataFile(_ fileName: String) -> Bool { Self(fileName: fileName) != nil }

    /// What the preview shows for `source`: the fenced code block of the language, so the code of a note and of a
    /// data file is drawn by the same renderer.
    public func previewMarkdown(for source: String) -> String {
        DiagramFile.fencedBlock(language: fenceLanguage, source: source)
    }
}
