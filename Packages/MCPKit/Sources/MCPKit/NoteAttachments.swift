import Foundation
import VaultKit

/// Where a new attachment goes (docs/05): the `attachments` folder next to a note, in a folder or in the root of the
/// vault, and the parts of its name.
struct AttachmentPlace: Sendable {
    var base: String
    var fileExtension: String
    var note: String?
    var directory: String
}

extension NoteWriter {
    /// Checks everything that can be checked before the bytes of the file are here.
    func attachmentPlace(name: String, note: String?, folder: String?) throws -> AttachmentPlace {
        guard let parts = AttachmentName.split(name) else {
            throw ToolError("'name' must be a file name with an extension, e.g. 'diagram.png'.")
        }
        guard !["md", "markdown", "n62lock"].contains(parts.fileExtension) else {
            throw ToolError("A note is not an attachment: use create_note.")
        }
        var directory = "attachments"
        if let note {
            guard folder == nil else { throw ToolError("Give 'note' or 'folder', not both.") }
            try policy.existing(note, writing: false)
            _ = try resolveExisting(note, notFound: "Note not found: \(note)")
            directory = VaultPath.join(VaultPath.parent(of: note), "attachments")
        } else if let folder {
            let found = try existingFolder(try policy.filePath(folder, role: "'folder'"))
            directory = VaultPath.join(found, "attachments")
        }
        let place = AttachmentPlace(
            base: parts.base, fileExtension: parts.fileExtension, note: note, directory: directory)
        try check(place)
        // A proposal is a note and cannot carry the bytes of a file: it would only be a name that does nothing.
        if actor.proposalsOnly {
            throw ToolError(
                "This token only proposes changes, and a file cannot be proposed. Nothing was saved: "
                    + "ask the owner to save the file or to give the token the write permission.")
        }
        return place
    }

    private func check(_ place: AttachmentPlace) throws {
        // The note may have been locked, or its folder protected, since the place was chosen.
        if let note = place.note { try policy.existing(note, writing: false) }
        try policy.allowed(VaultPath.join(place.directory, "x.\(place.fileExtension)"))
    }

    /// Gives the file a free name and lets `create` make it, both while no other writer changes the vault.
    /// - Returns: the path of the new file.
    func placeAttachment(
        _ place: AttachmentPlace, create: @escaping @Sendable (Vault, String) throws -> Void
    ) async throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = configuration.notes.timeZone
        let stamp = AttachmentName.stamp(configuration.notes.clock(), calendar: calendar)
        try Task.checkCancellation()
        do {
            return try await configuration.serializer.exclusively { [self] in
                try check(place)
                let taken = AttachmentName.takenNames(in: vault)
                let name = AttachmentName.firstFree(
                    stem: "\(place.base)-\(stamp)", fileExtension: place.fileExtension, taken: taken)
                let path = VaultPath.join(place.directory, name)
                try policy.allowed(path)
                try create(vault, path)
                return path
            }
        } catch let error as VaultError {
            throw Self.describe(error)
        }
    }

    func addNote(for file: StoredAttachment, place: AttachmentPlace) async throws -> String {
        let folder = VaultPath.parent(of: place.directory)
        let stem = (VaultPath.name(of: file.path) as NSString).deletingPathExtension
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = configuration.notes.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let text = "# \(place.base)\n\n\(formatter.string(from: configuration.notes.clock()))\n\n\(file.link)\n"
        return try await configuration.serializer.exclusively { [self] in
            var number = 1
            while true {
                let path = VaultPath.join(folder, number == 1 ? "\(stem).md" : "\(stem)-\(number).md")
                try policy.allowed(path)
                if try policy.entries(like: path).isEmpty {
                    try vault.createFile(Data(text.utf8), at: path)
                    return path
                }
                number += 1
            }
        }
    }

    // MARK: write_attachment

    func writeAttachment(name: String, data: Data, note: String?) async throws -> WriteDone {
        let place = try attachmentPlace(name: name, note: note, folder: nil)
        let stored = try await placeAttachment(place) { vault, path in try vault.createFile(data, at: path) }
        var done = WriteDone(
            outcome: .applied, path: stored, summary: "saved an attachment (\(data.count) bytes)", bytes: data.count)
        done.extra["link"] = .string(StoredAttachment.link(to: stored))
        return done
    }
}

/// A file that was stored in the vault.
public struct StoredAttachment: Sendable, Equatable {
    public var path: String
    /// What puts the file into a note.
    public var link: String

    static func link(to path: String) -> String { "![[\(VaultPath.name(of: path))]]" }
}

/// The place for one file that arrives outside of a tool call (an upload, docs/13). It is checked when it is made and
/// again when the file is stored, by the same rules as `write_attachment`.
public struct AttachmentSlot: Sendable {
    private let writer: NoteWriter
    private let place: AttachmentPlace

    /// - Throws: ``ToolError`` saying why the file cannot go there. `name` is the file name with its extension;
    ///   give `note`, `folder` (an existing one) or neither.
    public init(
        name: String, note: String?, folder: String?, writes: NoteWriteConfiguration, actor: WriteActor
    ) throws {
        guard !name.contains("/"), !name.contains("\\") else {
            throw ToolError("'name' is a file name without folders.")
        }
        writer = NoteWriter(writes, actor: actor)
        let note = try note.map { [writer] in try writer.policy.notePath($0, role: "'note'") }
        place = try writer.attachmentPlace(name: name, note: note, folder: folder)
    }

    /// Moves the file at `source` (complete, outside of the vault) to its place and never replaces anything.
    public func store(movingFrom source: URL, temporaryPrefix: String? = nil) async throws -> StoredAttachment {
        let path = try await writer.placeAttachment(place) { vault, path in
            try vault.createFile(movingFrom: source, at: path, temporaryPrefix: temporaryPrefix)
        }
        return StoredAttachment(path: path, link: StoredAttachment.link(to: path))
    }

    /// Makes a note for a stored file (its name, the date, the file embedded) in the folder whose `attachments`
    /// holds it. It never replaces a note.
    /// - Returns: the path of the note.
    public func addNote(for file: StoredAttachment) async throws -> String {
        try await writer.addNote(for: file, place: place)
    }
}
