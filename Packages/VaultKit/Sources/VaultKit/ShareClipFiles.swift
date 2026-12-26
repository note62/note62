import Foundation

/// A file that lies beside a record of the mailbox (docs/10).
public struct ShareClipFile: Codable, Equatable, Sendable {
    /// Where it is inside the folder of the files of the record: `<number>/<its name>`.
    public var path: String
    /// A picture that came without a file of its own (the photo library): it is stored like a photo inserted into a
    /// note, not like a picked file.
    public var photo: Bool

    public init(path: String, photo: Bool = false) {
        self.path = path
        self.photo = photo
    }
}

/// Why the Share extension did not take a file.
public enum ShareFileRefusal: Error, Equatable, Sendable {
    /// One share holds at most ``ShareClip/maximumFileCount`` files.
    case tooMany
    /// The file is bigger than an attachment may be.
    case tooLarge
    /// All files of one share together are bigger than ``ShareClip/maximumTotalSize``.
    case tooLargeTogether
    /// Not a file that can be attached (a folder, or nothing that can be read).
    case unsupported
}

extension ShareClip {
    public static let maximumFileCount = 20
    /// The biggest file that is stored as an attachment (bytes).
    public static let maximumFileSize = 256 * 1024 * 1024
    public static let maximumTotalSize = 512 * 1024 * 1024
}

/// The files of one share while the window of the extension is open: copied (never loaded into memory) into a hidden
/// folder of the mailbox, which ``ShareClipMailbox/submit(_:staging:)`` publishes together with the record.
public struct ShareStaging: Sendable {
    public let directory: URL
    public private(set) var files: [ShareClipFile] = []
    private var total = 0

    init(directory: URL) {
        self.directory = directory
    }

    /// Copies the file at `source` under its name. A copy that fails (a full disk) leaves nothing behind.
    public mutating func add(_ source: URL, photo: Bool = false) throws {
        guard files.count < ShareClip.maximumFileCount else { throw ShareFileRefusal.tooMany }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw ShareFileRefusal.unsupported }
        guard size <= ShareClip.maximumFileSize else { throw ShareFileRefusal.tooLarge }
        guard total + size <= ShareClip.maximumTotalSize else { throw ShareFileRefusal.tooLargeTogether }
        // A folder for every file, so two files of one name do not meet.
        let number = String(files.count)
        let folder = directory.appending(path: number, directoryHint: .isDirectory)
        let name = source.lastPathComponent
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appending(path: name)
            try FileManager.default.copyItem(at: source, to: target)
            #if os(iOS)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            #endif
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        total += size
        files.append(ShareClipFile(path: number + "/" + name, photo: photo))
    }

    /// Removes what was copied (Cancel).
    public func discard() {
        try? FileManager.default.removeItem(at: directory)
    }
}

extension ShareClipMailbox {
    private static let stagingPrefix = ".staging-"
    private static let filesExtension = "files"
    /// How long files without a record are left alone: a window of the extension may still be open.
    static let leftoverAge: TimeInterval = 24 * 60 * 60

    public func staging() -> ShareStaging {
        ShareStaging(
            directory: directory.appending(path: Self.stagingPrefix + UUID().uuidString, directoryHint: .isDirectory))
    }

    /// The folder of the files of the record called `id`.
    func filesDirectory(_ id: String) -> URL {
        directory.appending(path: id + "." + Self.filesExtension, directoryHint: .isDirectory)
    }

    /// Where `file` of the record `entry` is; `nil` when it is not there or its path leaves the folder.
    public func url(of file: ShareClipFile, in entry: Entry) -> URL? {
        // By scalars: a name that starts with a combining mark forms one character with the slash before it.
        let parts = file.path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let url = filesDirectory(entry.id).appending(path: file.path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Removes files that no record will ever name: a window that was closed or killed before Save.
    public func removeLeftovers(now: Date = Date(), fileManager: FileManager = .default) {
        let urls =
            (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for url in urls {
            let name = url.lastPathComponent
            let isStaging = name.hasPrefix(Self.stagingPrefix)
            let record = url.deletingPathExtension().appendingPathExtension(Self.recordExtension)
            let isOrphan =
                url.pathExtension == Self.filesExtension && !fileManager.fileExists(atPath: record.path)
            guard isStaging || isOrphan,
                let made = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                now.timeIntervalSince(made) > Self.leftoverAge
            else { continue }
            try? fileManager.removeItem(at: url)
        }
    }
}
