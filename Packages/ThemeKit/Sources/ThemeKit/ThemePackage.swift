import Foundation
import ZIPFoundation

/// Import and export of a theme as a `.note62theme` file: a zip archive of the theme folder (`<id>/theme.json`
/// and the optional `<id>/preview.css`). See `docs/14-temata.md`.
///
/// An archive is untrusted input, so importing is strict: only the two expected files are unpacked, in memory
/// and within the limits below (the sizes are counted while unpacking, not trusted from the headers); paths
/// that could leave the folder, symbolic links and anything unexpected reject the whole archive. The theme is
/// validated by `ThemeLoader` before it is installed, and the installation is atomic (the folder is prepared in
/// a hidden directory next to the destination and moved in one step).
public enum ThemePackage {
    public static let fileExtension = "note62theme"
    /// The maximum size of an archive file.
    public static let maxArchiveSize = 1024 * 1024
    /// The maximum number of entries (files and directories).
    public static let maxEntryCount = 8
    /// The maximum total size of the unpacked files.
    public static let maxUnpackedSize = ThemeParser.maxSize + ThemeLoader.maxPreviewCSSSize
    /// Entries larger than `compressionRatioThreshold` bytes may not be compressed better than this ratio.
    public static let maxCompressionRatio = 200
    public static let compressionRatioThreshold = 256 * 1024

    /// 2000-01-01, so that an export is reproducible.
    private static let fixedDate = Date(timeIntervalSince1970: 946_684_800)
    private static let allowedFiles: [String: Int] = [
        ThemeLoader.themeFileName: ThemeParser.maxSize,
        ThemeLoader.previewFileName: ThemeLoader.maxPreviewCSSSize,
    ]

    // MARK: Export

    /// The `.note62theme` archive of a theme folder. The theme is validated first, so an invalid theme is not
    /// exported.
    public static func export(themeFolder: URL) throws(ThemePackageError) -> Data {
        let loaded: LoadedTheme
        do { loaded = try ThemeLoader.load(directory: themeFolder) } catch { throw .invalidTheme(error) }
        guard let themeData = try? Data(contentsOf: themeFolder.appendingPathComponent(ThemeLoader.themeFileName))
        else { throw .fileSystem(ThemeLoader.themeFileName) }
        var files: [(name: String, data: Data)] = [(ThemeLoader.themeFileName, themeData)]
        // The file of the folder, also when the app does not use it: an export loses nothing.
        if loaded.previewCSS != nil || loaded.previewCSSProblem != nil {
            let url = themeFolder.appendingPathComponent(ThemeLoader.previewFileName)
            guard let css = try? Data(contentsOf: url) else { throw .fileSystem(ThemeLoader.previewFileName) }
            files.append((ThemeLoader.previewFileName, css))
        }
        let root = loaded.theme.id
        do {
            let archive = try Archive(data: Data(), accessMode: .create)
            try archive.addEntry(
                with: root + "/", type: .directory, uncompressedSize: Int64(0), modificationDate: fixedDate,
                provider: { _, _ in Data() })
            for file in files {
                try archive.addEntry(
                    with: root + "/" + file.name, type: .file, uncompressedSize: Int64(file.data.count),
                    modificationDate: fixedDate, compressionMethod: .deflate,
                    provider: { position, size in file.data.subdata(in: Int(position)..<(Int(position) + size)) })
            }
            guard let data = archive.data else { throw ThemePackageError.unreadableArchive }
            // The result must pass the same checks as an import, so no export is an archive that cannot be imported.
            _ = try unpack(data)
            return data
        } catch let error as ThemePackageError {
            throw error
        } catch {
            throw .fileSystem("\(error)")
        }
    }

    /// Writes the `.note62theme` archive of a theme folder to `file`.
    public static func export(themeFolder: URL, to file: URL) throws(ThemePackageError) {
        let data = try export(themeFolder: themeFolder)
        do { try data.write(to: file, options: .atomic) } catch { throw .fileSystem(file.lastPathComponent) }
    }

    // MARK: Import

    /// Installs the theme of a `.note62theme` file into `themesDirectory` (as `<id>/`) and returns it.
    public static func `import`(
        from file: URL, into themesDirectory: URL, replacingExisting: Bool = false
    ) throws(ThemePackageError) -> LoadedTheme {
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue
        if let size, size > maxArchiveSize { throw .archiveTooLarge }
        guard let data = try? Data(contentsOf: file) else { throw .fileSystem(file.lastPathComponent) }
        return try `import`(data: data, into: themesDirectory, replacingExisting: replacingExisting)
    }

    /// Installs the theme of a `.note62theme` archive into `themesDirectory` (as `<id>/`) and returns it. An
    /// installed theme with the same id is an error (`idCollision`) unless `replacingExisting`; the id of a
    /// built-in theme is always an error (`reservedID`). Nothing is changed when the import fails.
    public static func `import`(
        data: Data, into themesDirectory: URL, replacingExisting: Bool = false
    ) throws(ThemePackageError) -> LoadedTheme {
        guard data.count <= maxArchiveSize else { throw .archiveTooLarge }
        let unpacked = try unpack(data)
        let theme: Theme
        do { theme = try Theme(json: unpacked.themeJSON) } catch { throw .invalidTheme(error) }
        if let folder = unpacked.folder, folder != theme.id {
            throw .invalidTheme(
                ThemeValidationError(path: "id", message: "\(quoted(theme.id)) must equal the name of the folder"))
        }
        guard !Theme.builtIn.contains(where: { $0.id == theme.id }) else { throw .reservedID(theme.id) }

        let fileManager = FileManager.default
        let destination = themesDirectory.appendingPathComponent(theme.id)
        let exists = (try? fileManager.attributesOfItem(atPath: destination.path)) != nil
        if exists, !replacingExisting { throw .idCollision(theme.id) }

        let staging = themesDirectory.appendingPathComponent(".import-" + UUID().uuidString)
        let prepared = staging.appendingPathComponent(theme.id)
        do {
            try fileManager.createDirectory(at: prepared, withIntermediateDirectories: true)
        } catch {
            throw .fileSystem(themesDirectory.lastPathComponent)
        }
        defer { try? fileManager.removeItem(at: staging) }
        do {
            for (name, content) in unpacked.files {
                try content.write(to: prepared.appendingPathComponent(name))
            }
        } catch {
            throw .fileSystem(theme.id)
        }
        let loaded: LoadedTheme
        do { loaded = try ThemeLoader.load(directory: prepared) } catch { throw .invalidTheme(error) }
        do {
            if exists {
                // Portable replacement (replaceItemAt fails on Linux for a non-empty folder): move the old one
                // aside, move the new one in, delete the old one; on failure put the old one back.
                // A separate directory, so the name cannot collide with the prepared `<id>` folder (id `previous`).
                let asideDirectory = staging.appendingPathComponent("replaced-" + UUID().uuidString)
                try fileManager.createDirectory(at: asideDirectory, withIntermediateDirectories: false)
                let aside = asideDirectory.appendingPathComponent("old")
                try fileManager.moveItem(at: destination, to: aside)
                do {
                    try fileManager.moveItem(at: prepared, to: destination)
                } catch {
                    try? fileManager.moveItem(at: aside, to: destination)
                    throw error
                }
            } else {
                try fileManager.moveItem(at: prepared, to: destination)
            }
        } catch {
            throw .fileSystem(theme.id)
        }
        return loaded
    }

    // MARK: Unpacking

    private struct Unpacked {
        var folder: String?
        var files: [String: Data]
        var themeJSON: Data { files[ThemeLoader.themeFileName] ?? Data() }
    }

    private static func unpack(_ data: Data) throws(ThemePackageError) -> Unpacked {
        let archive: Archive
        do { archive = try Archive(data: data, accessMode: .read) } catch { throw .unreadableArchive }
        var entries: [Entry] = []
        for entry in archive {
            entries.append(entry)
            if entries.count > maxEntryCount { throw .tooManyEntries }
        }

        var folder: String?
        var files: [String: Data] = [:]
        var total = 0
        var seen = Set<String>()
        for entry in entries {
            let path = entry.path
            guard seen.insert(path).inserted else { throw .duplicateEntry(path) }
            let components = try safeComponents(path)
            switch entry.type {
            case .symlink:
                throw .symbolicLink(path)
            case .directory:
                // Only the folder of the theme itself.
                guard components.count == 1, folder == nil || folder == components[0] else {
                    throw .unexpectedFile(path)
                }
                folder = components[0]
            case .file:
                let name = components.last ?? ""
                guard components.count <= 2, let limit = allowedFiles[name] else { throw .unexpectedFile(path) }
                let parent = components.count == 2 ? components[0] : nil
                if files.isEmpty, folder == nil {
                    folder = parent
                } else if folder != parent {
                    throw .unexpectedFile(path)
                }
                files[name] = try read(entry, from: archive, limit: limit, total: &total)
            }
        }
        guard files[ThemeLoader.themeFileName] != nil else { throw .missingThemeFile }
        return Unpacked(folder: folder, files: files)
    }

    /// The components of an entry path; rejects everything that is not a plain relative path.
    private static func safeComponents(_ path: String) throws(ThemePackageError) -> [String] {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let bad =
            path.isEmpty || path.hasPrefix("/") || path.contains("\\") || path.contains("\0")
            || parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains(":") })
        if bad { throw .unsafePath(path) }
        return parts
    }

    private static func read(
        _ entry: Entry, from archive: Archive, limit: Int, total: inout Int
    ) throws(ThemePackageError) -> Data {
        let path = entry.path
        guard entry.uncompressedSize <= UInt64(limit) else { throw .fileTooLarge(path) }
        let ratio = entry.uncompressedSize / max(entry.compressedSize, 1)
        if entry.uncompressedSize > UInt64(compressionRatioThreshold) && ratio > UInt64(maxCompressionRatio) {
            throw .suspiciousCompression(path)
        }
        var content = Data()
        var failure: ThemePackageError?
        let budget = maxUnpackedSize - total
        do {
            let checksum = try archive.extract(entry) { chunk in
                // The real size counts, not the one in the header.
                if content.count + chunk.count > limit {
                    failure = .fileTooLarge(path)
                } else if content.count + chunk.count > budget {
                    failure = .unpackedTooLarge
                }
                if failure != nil { throw CancellationError() }
                content.append(chunk)
            }
            // ZIPFoundation returns the computed checksum but does not compare it with the stored one.
            guard checksum == entry.checksum else { throw ThemePackageError.corruptedEntry(path) }
        } catch let error as ThemePackageError {
            throw error
        } catch {
            throw failure ?? .unreadableArchive
        }
        total += content.count
        return content
    }
}
