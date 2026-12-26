import Foundation

/// The mailbox of the Share extension (docs/10, "Sdílení do Note62"): a folder in the shared container (App Group)
/// where the extension leaves one JSON file per ``ShareClip`` and the app picks them up. A record is published
/// atomically (written under a hidden name, then renamed), so the app never reads half of one.
public struct ShareClipMailbox: Sendable {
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

    /// The mailbox in the shared container of `group`, `nil` without one (see ``SharedContainer``): then there is
    /// no mailbox and nothing happens.
    public static func shared(group: String?, fileManager: FileManager = .default) -> ShareClipMailbox? {
        guard case .success(let container) = SharedContainer.url(group: group, fileManager: fileManager) else {
            return nil
        }
        return ShareClipMailbox(directory: container.appending(path: Self.folderName, directoryHint: .isDirectory))
    }

    /// The mailbox of the running app or extension.
    public static func shared(bundle: Bundle = .main) -> ShareClipMailbox? {
        shared(group: SharedContainer.identifier(bundle: bundle))
    }

    /// Leaves `clip` in the mailbox (the extension does this, then ends), with the files of `staging`: they are in
    /// place before the record that names them appears.
    /// - Returns: the record that was written.
    @discardableResult
    public func submit(
        _ clip: ShareClip, staging: ShareStaging? = nil, fileManager: FileManager = .default
    ) throws -> Entry {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var clip = clip
        let files = staging?.files ?? []
        if !files.isEmpty { clip.files = files }
        let data = try ShareClip.encoder().encode(clip)
        let id = UUID().uuidString
        let name = id + "." + Self.recordExtension
        let temporary = directory.appending(path: "." + name + ".tmp")
        let final = directory.appending(path: name)
        let published = filesDirectory(id)
        do {
            if let staging, !files.isEmpty { try fileManager.moveItem(at: staging.directory, to: published) }
            try SharedContainer.write(data, to: temporary)
            try fileManager.moveItem(at: temporary, to: final)
        } catch {
            // Back where the next try of Save finds it.
            try? fileManager.removeItem(at: temporary)
            if let staging { try? fileManager.moveItem(at: published, to: staging.directory) }
            throw error
        }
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

    /// The clip in `entry`; throws a `DecodingError` when the file is not a valid record, another error when it
    /// cannot be read now (the device is locked).
    public func read(_ entry: Entry) throws -> ShareClip {
        try ShareClip.decoder().decode(ShareClip.self, from: Data(contentsOf: entry.url))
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
