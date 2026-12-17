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

/// `rename(2)`: moves a file onto a name in one step, replacing what has that name. (Named so, because the stores
/// have a method `rename` of their own.)
private func posixRename(_ from: String, _ to: String) -> Int32 { rename(from, to) }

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

    /// Moves a file onto a path in one step (`rename(2)`); tests replace it to make a move fail.
    var move: @Sendable (_ from: String, _ to: String) -> Int32 = posixRename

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
        // The same bytes are not written again (Git sees no change, the modification time stays).
        if (try? Data(contentsOf: url)) == data { return }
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
    ///
    /// The new content is written to a temporary file in the folder and moved to the new name in one step (also on a
    /// file system that does not tell the two cases apart, where it replaces the old file); the old name is removed
    /// afterwards, when it is still a file of its own. A failure before the move changes nothing, and one after
    /// it removes the new file again, so there is never a half done rename.
    public func rename(from old: String, to new: String) throws {
        let source = try load(name: old)
        let oldKey = old.precomposedStringWithCanonicalMapping
        let newKey = new.precomposedStringWithCanonicalMapping
        guard oldKey != newKey else { return }
        let target = try fileURL(newKey)
        let oldURL = try fileURL(oldKey)
        let entries = listing()
        // No other file may have exactly the new name (on a file system that tells the cases apart).
        if entries.contains(newKey + ".json") { throw SavedViewError.exists(newKey) }
        let caseOnly = oldKey.lowercased() == newKey.lowercased()
        if !caseOnly {
            if FileManager.default.fileExists(atPath: target.path) { throw SavedViewError.exists(newKey) }
            // A view that differs from another one only in case is refused, as when saving.
            for file in entries where file.hasSuffix(".json") {
                let other = String(file.dropLast(5)).precomposedStringWithCanonicalMapping
                if other.lowercased() == newKey.lowercased() { throw SavedViewError.nameConflict(other) }
            }
        }
        try checkFolder(create: false)
        try checkNotLink(oldURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(SavedView(name: newKey, definitionText: source.definition))
        data.append(0x0A)
        // Beside the folder of the views, in `.note62`, where `*.tmp` is not synchronized.
        let originalData = try? Data(contentsOf: oldURL)
        let temporary = folderURL.deletingLastPathComponent().appendingPathComponent(
            "view-" + UUID().uuidString + ".tmp")
        do {
            try data.write(to: temporary, options: .atomic)
            try checkNotLink(target)
            guard move(temporary.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        // Where the file system ignores the case, the move above replaced the content of the one file and may have
        // left it under its old spelling; renaming it onto the new spelling then only changes the case.
        let remaining = listing()
        let hasOld = remaining.contains(oldKey + ".json")
        let hasNew = remaining.contains(newKey + ".json")
        if hasOld && hasNew {
            // Two files (the file system tells the cases apart): the old one goes.
            do {
                try FileManager.default.removeItem(at: oldURL)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        } else if hasOld {
            guard move(oldURL.path, target.path) == 0 else {
                // The one file has the new content under the old spelling: give it back what it had.
                if let originalData { try? originalData.write(to: oldURL, options: .atomic) }
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.path])
            }
        }
    }

    /// The names of the files in the folder, in the normalization the names of the views have (a file system may
    /// give them decomposed).
    private func listing() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folderURL.path)) ?? []).map {
            $0.precomposedStringWithCanonicalMapping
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
