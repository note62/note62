import Foundation
import VaultKit

/// A saved view (docs/18): a name and a definition in the same text as a ` ```view ` block, in
/// `.note62/views/<name>.json`.
public struct SavedView: Sendable, Hashable, Codable {
    public static let formatVersion = 1

    public var formatVersion: Int
    public var name: String
    /// The body of a `view` block.
    public var definition: String

    public init(name: String, definition: ViewDefinition) {
        self.formatVersion = Self.formatVersion
        self.name = name
        self.definition = definition.blockText
    }

    /// A view with the text of its definition as the user wrote it (comments, the order of the keys). The text is
    /// not checked here; ``parsedDefinition()`` says whether it can be read.
    public init(name: String, definitionText: String) {
        self.formatVersion = Self.formatVersion
        self.name = name
        self.definition = definitionText
    }

    /// The definition, or why it cannot be read (a file written by hand or by a newer version).
    public func parsedDefinition() -> Result<ViewDefinition, ViewDefinitionError> {
        ViewDefinition.parse(block: definition)
    }
}

public enum SavedViewError: Error, Sendable, Hashable {
    /// The name is empty, too long, starts with `.` or contains `/`, `\` or a control character.
    case invalidName(String)
    case notFound(String)
    /// The file is not a saved view this version understands.
    case unreadable(name: String, reason: String)
    /// `.note62/views` or a file in it is a symbolic link or not what it should be.
    case unsafePath(String)
    /// Another view has the same name but for the case (the files of the two would be one on some systems).
    case nameConflict(String)
    /// A view of that name exists already (a rename does not replace it).
    case exists(String)
    /// The `name` inside the file is not the name of the file.
    case nameMismatch(file: String, name: String)
}

/// The saved views of a vault, synchronized with it like the other files of `.note62/` (docs/01). `VaultKit` has no
/// API for the files of `.note62/` yet, so the store writes them itself: atomically (a temporary file next to it,
/// then a rename), and it refuses symbolic links.
public struct SavedViewStore: Sendable {
    public static let folderName = "views"

    public let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    private var folderURL: URL {
        vault.rootURL.appendingPathComponent(Vault.metadataFolderName, isDirectory: true)
            .appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// The names of the saved views in order of the text, and for a file that cannot be read why.
    public func list() throws -> [(name: String, view: Result<SavedView, SavedViewError>)] {
        try checkFolder(create: false)
        guard FileManager.default.fileExists(atPath: folderURL.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(atPath: folderURL.path).filter { $0.hasSuffix(".json") }
        return files.map { file in String(file.dropLast(5)) }.sorted { ViewValue.compareText($0, $1) < 0 }.map { name in
            (
                name,
                Result { try load(name: name) }.mapError {
                    ($0 as? SavedViewError) ?? .unreadable(name: name, reason: "\($0)")
                }
            )
        }
    }

    public func load(name: String) throws -> SavedView {
        let url = try fileURL(name)
        try checkFolder(create: false)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SavedViewError.notFound(name) }
        try checkNotLink(url)
        do {
            let view = try JSONDecoder().decode(SavedView.self, from: Data(contentsOf: url))
            guard view.formatVersion <= SavedView.formatVersion else {
                throw SavedViewError.unreadable(name: name, reason: "format version \(view.formatVersion) is newer")
            }
            guard view.name.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping else {
                throw SavedViewError.nameMismatch(file: name, name: view.name)
            }
            return view
        } catch let error as SavedViewError {
            throw error
        } catch {
            throw SavedViewError.unreadable(name: name, reason: "\(error)")
        }
    }

    /// Writes a view (replacing one of the same name). The name is the file name, so it is also the name of the view.
    public func save(_ view: SavedView) throws {
        let url = try fileURL(view.name)
        try checkFolder(create: true)
        try checkNotLink(url)
        // A view that differs only in case would be the same file on a case-insensitive file system.
        let wanted = view.name.precomposedStringWithCanonicalMapping
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folderURL.path) {
            for file in names where file.hasSuffix(".json") {
                let other = String(file.dropLast(5)).precomposedStringWithCanonicalMapping
                if other != wanted, other.lowercased() == wanted.lowercased() {
                    throw SavedViewError.nameConflict(String(file.dropLast(5)))
                }
            }
        }
        // Never overwrite what a newer version of the app wrote.
        let existing = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FormatHeader.self, from: $0) }
        if let existing, existing.formatVersion > SavedView.formatVersion {
            throw SavedViewError.unreadable(
                name: view.name, reason: "format version \(existing.formatVersion) is newer")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(view)
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }

    public func delete(name: String) throws {
        let url = try fileURL(name)
        try checkFolder(create: false)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SavedViewError.notFound(name) }
        try checkNotLink(url)
        try FileManager.default.removeItem(at: url)
    }

    /// Gives a view another name; its definition text stays as it is. A name that is the old one written in another
    /// case is allowed, any other name of a view that exists is refused (``SavedViewError/exists(_:)``).
    public func rename(from old: String, to new: String) throws {
        let source = try load(name: old)
        let oldKey = old.precomposedStringWithCanonicalMapping
        let newKey = new.precomposedStringWithCanonicalMapping
        guard oldKey != newKey else { return }
        _ = try fileURL(new)
        if oldKey.lowercased() != newKey.lowercased(), FileManager.default.fileExists(atPath: try fileURL(new).path) {
            throw SavedViewError.exists(newKey)
        }
        let renamed = SavedView(name: newKey, definitionText: source.definition)
        if oldKey.lowercased() == newKey.lowercased() {
            // The same file on a case-insensitive file system: the old one goes first.
            try delete(name: old)
            do {
                try save(renamed)
            } catch {
                try? save(source)
                throw error
            }
        } else {
            try save(renamed)
            try delete(name: old)
        }
    }

    private struct FormatHeader: Decodable { var formatVersion: Int }

    // MARK: Paths

    private func fileURL(_ name: String) throws -> URL {
        let trimmed = name.precomposedStringWithCanonicalMapping
        guard !trimmed.isEmpty, trimmed.utf8.count <= 200, trimmed == trimmed.trimmingCharacters(in: .whitespaces),
            !trimmed.hasPrefix("."), !trimmed.contains("/"), !trimmed.contains("\\"),
            !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw SavedViewError.invalidName(name) }
        return folderURL.appendingPathComponent(trimmed + ".json", isDirectory: false)
    }

    private func checkNotLink(_ url: URL) throws {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw SavedViewError.unsafePath(url.lastPathComponent)
        }
    }

    private func checkFolder(create: Bool) throws {
        try vault.verifyRoot()
        let metadata = folderURL.deletingLastPathComponent()
        for url in [metadata, folderURL] {
            if FileManager.default.fileExists(atPath: url.path) {
                try checkNotLink(url)
            } else if create {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
        }
    }
}
