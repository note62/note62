import Foundation

/// What an extension leaves for the app in a ``RecordMailbox``.
public protocol MailboxRecord: Codable, Sendable {
    /// The name of the mailbox folder in the shared container.
    static var folderName: String { get }
    /// Whether the app may have to read the record while the device is locked (after the first unlock).
    static var isReadableWhenLocked: Bool { get }
    static func encoder() -> JSONEncoder
    static func decoder() -> JSONDecoder
}

extension ShareClip: MailboxRecord {
    public static var folderName: String { "ShareClips" }
    public static var isReadableWhenLocked: Bool { false }
}

/// The mailbox of the Share extension (docs/10, "Sdílení do Note62").
public typealias ShareClipMailbox = RecordMailbox<ShareClip>

/// A folder in the shared container (App Group) where an extension leaves one JSON file per record and the app picks
/// them up. A record is published atomically (written under a hidden name, then renamed), so the app never reads half
/// of one. It is deleted only after it was handled; one that cannot be read is put aside.
public struct RecordMailbox<Record: MailboxRecord>: Sendable {
    /// The subfolder that keeps the records that could not be read, with the reason beside each.
    static var rejectedFolder: String { "rejected" }
    static var recordExtension: String { "json" }
    static var doneExtension: String { "done" }

    /// One record waiting in the mailbox.
    public struct Entry: Equatable, Sendable {
        public let url: URL
        public var name: String { url.lastPathComponent }
        /// The identity of the record (its name without the extension).
        public var id: String { url.deletingPathExtension().lastPathComponent }

        /// Entries of one mailbox are the same when the file is (the temporary folder has two spellings on macOS).
        public static func == (lhs: Entry, rhs: Entry) -> Bool { lhs.name == rhs.name }
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The mailbox in the shared container of `group`, `nil` without one (see ``SharedContainer``): then there is
    /// no mailbox and nothing happens.
    public static func shared(group: String?, fileManager: FileManager = .default) -> Self? {
        guard case .success(let container) = SharedContainer.url(group: group, fileManager: fileManager) else {
            return nil
        }
        return Self(directory: container.appending(path: Record.folderName, directoryHint: .isDirectory))
    }

    /// The mailbox of the running app or extension.
    public static func shared(bundle: Bundle = .main) -> Self? {
        shared(group: SharedContainer.identifier(bundle: bundle))
    }

    /// Leaves `record` in the mailbox.
    /// - Returns: the record that was written.
    @discardableResult
    public func submit(_ record: Record, fileManager: FileManager = .default) throws -> Entry {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return try publish(record, id: UUID().uuidString, fileManager: fileManager)
    }

    /// Writes the record under a hidden name and renames it.
    func publish(_ record: Record, id: String, fileManager: FileManager) throws -> Entry {
        let data = try Record.encoder().encode(record)
        let name = id + "." + Self.recordExtension
        let temporary = directory.appending(path: "." + name + ".tmp")
        let final = directory.appending(path: name)
        do {
            try SharedContainer.write(data, to: temporary, untilFirstUnlock: Record.isReadableWhenLocked)
            try fileManager.moveItem(at: temporary, to: final)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return Entry(url: final)
    }

    /// Writes `record` in place of the one in `entry`, which keeps its identity, its mark and its turn.
    public func replace(_ entry: Entry, with record: Record, fileManager: FileManager = .default) throws {
        let written = try fileManager.attributesOfItem(atPath: entry.url.path)[.modificationDate]
        try SharedContainer.write(
            Record.encoder().encode(record), to: entry.url, untilFirstUnlock: Record.isReadableWhenLocked)
        if let written { try? fileManager.setAttributes([.modificationDate: written], ofItemAtPath: entry.url.path) }
    }

    /// The records waiting, the oldest first (records written in one moment: by name).
    public func pending(fileManager: FileManager = .default) -> [Entry] {
        let urls =
            (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        let dated = urls.filter { $0.pathExtension == Self.recordExtension }.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return (url, values?.contentModificationDate ?? .distantPast)
        }
        return dated.sorted { ($0.1, $0.0.lastPathComponent) < ($1.1, $1.0.lastPathComponent) }.map { Entry(url: $0.0) }
    }

    /// The record in `entry`; throws a `DecodingError` when the file is not a valid record, another error when it
    /// cannot be read now (the device is locked).
    public func read(_ entry: Entry) throws -> Record {
        try Record.decoder().decode(Record.self, from: Data(contentsOf: entry.url))
    }

    /// Notes that the note of `entry` was written (`note` is its vault path): a record that stays after this (its
    /// deletion failed, the app ended) is not written again, only deleted.
    public func markDone(_ entry: Entry, note: String, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try SharedContainer.write(Data(note.utf8), to: marker(for: entry))
    }

    /// The vault path of the note that was written for `entry`, `nil` when it was not (see ``markDone(_:note:)``).
    public func doneNote(for entry: Entry) -> String? {
        try? String(contentsOf: marker(for: entry), encoding: .utf8)
    }

    /// Takes the mark of ``markDone(_:note:)`` back: the write it was made for failed.
    public func clearDone(_ entry: Entry, fileManager: FileManager = .default) throws {
        try fileManager.removeItem(at: marker(for: entry))
    }

    /// Deletes a record that was handled, with its mark.
    public func remove(_ entry: Entry, fileManager: FileManager = .default) throws {
        try fileManager.removeItem(at: entry.url)
        try? fileManager.removeItem(at: filesDirectory(entry.id))
        try? fileManager.removeItem(at: marker(for: entry))
    }

    private func marker(for entry: Entry) -> URL {
        directory.appending(path: entry.name + "." + Self.doneExtension)
    }

    /// Puts a record that cannot be handled aside, with `reason` in a file of the same name (`.error.txt`): it is
    /// never deleted unread.
    public func reject(_ entry: Entry, reason: String, fileManager: FileManager = .default) throws {
        let folder = directory.appending(path: Self.rejectedFolder, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: entry.name)
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        try fileManager.moveItem(at: entry.url, to: target)
        let kept = folder.appending(path: filesDirectory(entry.id).lastPathComponent)
        try? fileManager.removeItem(at: kept)
        try? fileManager.moveItem(at: filesDirectory(entry.id), to: kept)
        try? fileManager.removeItem(at: marker(for: entry))
        try? Data(reason.utf8).write(to: folder.appending(path: entry.name + ".error.txt"), options: .atomic)
    }

    /// Calls `onChange` (on a background queue) whenever something is added to or removed from the mailbox folder
    /// (the folder is made when it is missing). The watch ends with the returned object. `nil` when the folder cannot
    /// be watched (and always off Apple platforms).
    public func watch(onChange: @escaping @Sendable () -> Void) -> Watch? {
        #if canImport(Darwin)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .global(qos: .utility))
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return Watch(source: source)
        #else
        return nil
        #endif
    }

    /// A running watch of the folder; it stops when this is released.
    #if canImport(Darwin)
    public final class Watch: @unchecked Sendable {
        private let source: DispatchSourceFileSystemObject

        fileprivate init(source: DispatchSourceFileSystemObject) {
            self.source = source
        }

        public func cancel() { source.cancel() }

        deinit { source.cancel() }
    }
    #else
    public final class Watch: Sendable {
        public func cancel() {}
    }
    #endif
}
