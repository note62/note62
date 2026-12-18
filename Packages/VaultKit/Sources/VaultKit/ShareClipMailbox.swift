import Foundation

/// The mailbox of the Share extension (docs/10, "Sdílení do Note62"): a folder in the shared container (App Group)
/// where the extension leaves one JSON file per ``ShareClip`` and the app picks them up. A record is published
/// atomically (written under a hidden name, then renamed), so the app never reads half of one.
public struct ShareClipMailbox: Sendable {
    /// The key of the `Info.plist` that holds the App Group identifier (the build setting `NOTE62_APP_GROUP`; the
    /// team prefix is part of the value that comes from `Config/Local.xcconfig`, never from the repository).
    public static let infoKey = "Note62AppGroup"
    /// The name of the mailbox folder in the shared container.
    public static let folderName = "ShareClips"
    /// The subfolder that keeps the records that could not be read, with the reason beside each.
    static let rejectedFolder = "rejected"
    static let recordExtension = "json"
    static let doneExtension = "done"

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

    /// The mailbox in the shared container of `group`, `nil` without an App Group (an empty identifier, an unsigned
    /// build, tests): then there is no mailbox and nothing happens.
    public static func shared(group: String?, fileManager: FileManager = .default) -> ShareClipMailbox? {
        #if canImport(Darwin)
        guard let group, !group.isEmpty,
            let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return ShareClipMailbox(directory: container.appending(path: Self.folderName, directoryHint: .isDirectory))
        #else
        // App Groups exist only on Apple platforms.
        return nil
        #endif
    }

    /// The mailbox of the running app, from the App Group in its `Info.plist` (see ``infoKey``).
    public static func shared(bundle: Bundle = .main) -> ShareClipMailbox? {
        shared(group: bundle.object(forInfoDictionaryKey: infoKey) as? String)
    }

    /// Leaves `clip` in the mailbox (the extension does this, then ends).
    /// - Returns: the record that was written.
    @discardableResult
    public func submit(_ clip: ShareClip, fileManager: FileManager = .default) throws -> Entry {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try ShareClip.encoder().encode(clip)
        let name = UUID().uuidString + "." + Self.recordExtension
        let temporary = directory.appending(path: "." + name + ".tmp")
        try data.write(to: temporary, options: .atomic)
        let final = directory.appending(path: name)
        try fileManager.moveItem(at: temporary, to: final)
        return Entry(url: final)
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

    /// The clip in `entry`; throws when the file is not a valid record.
    public func read(_ entry: Entry) throws -> ShareClip {
        try ShareClip.decoder().decode(ShareClip.self, from: Data(contentsOf: entry.url))
    }

    /// Notes that the note of `entry` was written (`note` is its vault path): a record that stays after this (its
    /// deletion failed, the app ended) is not written again, only deleted.
    public func markDone(_ entry: Entry, note: String, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(note.utf8).write(to: marker(for: entry), options: .atomic)
    }

    /// The vault path of the note that was written for `entry`, `nil` when it was not (see ``markDone(_:note:)``).
    public func doneNote(for entry: Entry) -> String? {
        try? String(contentsOf: marker(for: entry), encoding: .utf8)
    }

    /// Deletes a record that was handled, with its mark.
    public func remove(_ entry: Entry, fileManager: FileManager = .default) throws {
        try fileManager.removeItem(at: entry.url)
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
