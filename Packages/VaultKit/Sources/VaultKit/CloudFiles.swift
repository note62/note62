import Foundation

// Files a provider (iCloud Drive and others) keeps without their content: a "dataless" file (the `SF_DATALESS` flag)
// or an older iCloud placeholder `.Name.icloud` standing for `Name`. Such a file is not deleted, empty or changed:
// the vault lists it under its own name, marked as not downloaded, and refuses to read or write it (docs/01).

/// What the vault asks the system about files of a provider. Tests give a simulated one.
public protocol CloudFileSource: Sendable {
    /// Whether an item with these `st_flags` is there without its content.
    func isDataless(path: String, flags: UInt32) -> Bool
    /// Asks the provider to download the item. Returns at once.
    func requestDownload(of url: URL)
}

public struct SystemCloudFileSource: CloudFileSource {
    /// `SF_DATALESS` of `<sys/stat.h>`.
    private static let datalessFlag: UInt32 = 0x4000_0000

    public init() {}

    public func isDataless(path: String, flags: UInt32) -> Bool {
        #if canImport(Darwin)
        return flags & Self.datalessFlag != 0
        #else
        return false
        #endif
    }

    public func requestDownload(of url: URL) {
        #if canImport(Darwin)
        // iCloud Drive (also a placeholder); other providers ignore it and answer the coordinated read, which waits
        // for the download on a thread of its own.
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        DispatchQueue.global(qos: .utility).async {
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { _ in }
        }
        #endif
    }
}

/// The names of the placeholders iCloud Drive keeps instead of a file it has not downloaded.
public enum CloudPlaceholder {
    private static let suffix = ".icloud"

    /// The file `name` stands for, `nil` when `name` is not a placeholder.
    public static func realName(of name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(suffix), name.count > suffix.count + 1 else { return nil }
        return String(name.dropFirst().dropLast(suffix.count))
    }

    public static func name(for realName: String) -> String { ".\(realName)\(suffix)" }

    /// Whether the folder of `path` (an absolute path) holds a placeholder for it and not the file itself.
    static func standsIn(for path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(name(for: url.lastPathComponent))
        return FileKind.of(path: path) == .missing && FileKind.of(path: placeholder.path) == .file
    }
}

extension Vault {
    /// Whether the content of the file at `path` is on this device. `false` for a dataless file and for one that only
    /// has a placeholder; `true` for anything else, also a missing file.
    public func isDownloaded(_ path: String) -> Bool {
        let absolute = rootURL.appendingPathComponent(path).path
        guard let status = FileStatus(path: absolute) else { return !CloudPlaceholder.standsIn(for: absolute) }
        return status.kind != .regular || !cloud.isDataless(path: absolute, flags: status.flags)
    }

    /// Asks the provider to download the file at `path`.
    public func requestDownload(_ path: String) {
        guard let url = try? url(for: path) else { return }
        cloud.requestDownload(of: url)
    }

    /// Nothing is written over a file whose content is not here: what it holds is not known.
    func requireDownloaded(_ path: String) throws {
        guard isDownloaded(path) else {
            requestDownload(path)
            throw VaultError.notDownloaded(path)
        }
    }
}
