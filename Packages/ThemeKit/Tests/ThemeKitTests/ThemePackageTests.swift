import Foundation
import Testing
import ZIPFoundation

@testable import ThemeKit

private struct ZipEntry {
    var path: String
    var type: Entry.EntryType = .file
    var data = Data()
    var compress = false
}

private func makeZip(_ entries: [ZipEntry]) throws -> Data {
    let archive = try Archive(data: Data(), accessMode: .create)
    for entry in entries {
        try archive.addEntry(
            with: entry.path, type: entry.type, uncompressedSize: Int64(entry.data.count),
            compressionMethod: entry.compress ? .deflate : .none,
            provider: { position, size in entry.data.subdata(in: Int(position)..<(Int(position) + size)) })
    }
    return try #require(archive.data)
}

private func theme(_ id: String = "mine") -> ZipEntry {
    ZipEntry(path: "\(id)/theme.json", data: themeJSON(id: id))
}

private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("themekit-pkg-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func expectError(
    _ expected: ThemePackageError, _ data: Data, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    do {
        _ = try ThemePackage.import(data: data, into: target)
        Issue.record("expected \(expected)", sourceLocation: sourceLocation)
    } catch {
        #expect(error == expected, sourceLocation: sourceLocation)
    }
    // A rejected archive leaves nothing behind (not even the staging directory).
    #expect(
        ((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).isEmpty,
        sourceLocation: sourceLocation)
}

// MARK: Round trip

@Test func exportAndImportRoundTrip() throws {
    let source = try makeDirectory()
    let target = try makeDirectory()
    defer {
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: target)
    }
    let folder = source.appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try themeJSON(id: "mine").write(to: folder.appendingPathComponent("theme.json"))
    try Data("h1 { color: red }".utf8).write(to: folder.appendingPathComponent("preview.css"))

    let archive = try ThemePackage.export(themeFolder: folder)
    #expect(archive == (try ThemePackage.export(themeFolder: folder)), "export is reproducible")
    let loaded = try ThemePackage.import(data: archive, into: target)
    #expect(loaded.theme.id == "mine")
    #expect(loaded.previewCSS == "h1 { color: red }")
    let reloaded = try ThemeLoader.load(directory: target.appendingPathComponent("mine"))
    #expect(reloaded == loaded)
    #expect(try Data(contentsOf: target.appendingPathComponent("mine/theme.json")) == themeJSON(id: "mine"))
}

@Test func exportToAFileAndImportFromIt() throws {
    let source = try makeDirectory()
    let target = try makeDirectory()
    defer {
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: target)
    }
    let folder = source.appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try themeJSON(id: "mine").write(to: folder.appendingPathComponent("theme.json"))
    let file = source.appendingPathComponent("mine.\(ThemePackage.fileExtension)")
    try ThemePackage.export(themeFolder: folder, to: file)
    let loaded = try ThemePackage.import(from: file, into: target)
    #expect(loaded.theme.id == "mine")
    #expect(loaded.previewCSS == nil)
}

@Test func repetitiveCSSRoundTrips() throws {
    let source = try makeDirectory()
    let target = try makeDirectory()
    defer {
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: target)
    }
    let folder = source.appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try themeJSON(id: "mine").write(to: folder.appendingPathComponent("theme.json"))
    let css = String(repeating: "a", count: 100 * 1024)
    try Data(css.utf8).write(to: folder.appendingPathComponent("preview.css"))
    let loaded = try ThemePackage.import(data: try ThemePackage.export(themeFolder: folder), into: target)
    #expect(loaded.previewCSS == css)

    // A file that would not be importable is not exported either.
    try Data(String(repeating: "a", count: 500 * 1024).utf8).write(to: folder.appendingPathComponent("preview.css"))
    #expect(throws: ThemePackageError.suspiciousCompression("mine/preview.css")) {
        try ThemePackage.export(themeFolder: folder)
    }
}

@Test func exportRejectsAnInvalidTheme() throws {
    let source = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: source) }
    let folder = source.appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: folder.appendingPathComponent("theme.json"))
    do {
        _ = try ThemePackage.export(themeFolder: folder)
        Issue.record("expected an error")
    } catch {
        guard case .invalidTheme = error else {
            Issue.record("\(error)")
            return
        }
    }
}

@Test func importsAFlatArchive() throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    let zip = try makeZip([ZipEntry(path: "theme.json", data: themeJSON(id: "flat"))])
    #expect(try ThemePackage.import(data: zip, into: target).theme.id == "flat")
}

@Test func createsTheThemesDirectoryWhenMissing() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("a/b")
    #expect(try ThemePackage.import(data: try makeZip([theme()]), into: target).theme.id == "mine")
}

// MARK: Collisions

@Test func existingThemeIsKeptUnlessReplacingIsRequested() throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    let first = try makeZip([theme(), ZipEntry(path: "mine/preview.css", data: Data("a {}".utf8))])
    _ = try ThemePackage.import(data: first, into: target)

    let second = try makeZip([theme()])
    #expect(throws: ThemePackageError.idCollision("mine")) {
        try ThemePackage.import(data: second, into: target)
    }
    #expect(try ThemeLoader.load(directory: target.appendingPathComponent("mine")).previewCSS == "a {}")

    let replaced = try ThemePackage.import(data: second, into: target, replacingExisting: true)
    #expect(replaced.previewCSS == nil)
    #expect(try ThemeLoader.load(directory: target.appendingPathComponent("mine")).previewCSS == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["mine"])
}

@Test func failedReplacementKeepsTheInstalledTheme() throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    _ = try ThemePackage.import(data: try makeZip([theme()]), into: target)
    let bad = try makeZip([ZipEntry(path: "mine/theme.json", data: Data("{}".utf8))])
    #expect(throws: ThemePackageError.self) {
        try ThemePackage.import(data: bad, into: target, replacingExisting: true)
    }
    #expect(try ThemeLoader.load(directory: target.appendingPathComponent("mine")).theme.id == "mine")
}

@Test func builtInIDsAreReserved() throws {
    let zip = try makeZip([theme("paper")])
    try expectError(.reservedID("paper"), zip)
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    #expect(throws: ThemePackageError.reservedID("paper")) {
        try ThemePackage.import(data: zip, into: target, replacingExisting: true)
    }
}

// MARK: Bad archives

@Test func rejectsPathsThatLeaveTheFolder() throws {
    for path in [
        "../theme.json", "mine/../../theme.json", "/etc/theme.json", "mine\\..\\theme.json", "C:/theme.json",
        "mine//theme.json", "./theme.json",
    ] {
        let zip = try makeZip([ZipEntry(path: path, data: themeJSON(id: "mine"))])
        try expectError(.unsafePath(path), zip)
    }
}

@Test func rejectsSymbolicLinks() throws {
    let zip = try makeZip([
        theme(), ZipEntry(path: "mine/preview.css", type: .symlink, data: Data("/etc/passwd".utf8)),
    ])
    try expectError(.symbolicLink("mine/preview.css"), zip)
}

@Test func rejectsUnexpectedFilesAndLayouts() throws {
    try expectError(
        .unexpectedFile("mine/font.ttf"), try makeZip([theme(), ZipEntry(path: "mine/font.ttf", data: Data([1]))]))
    try expectError(
        .unexpectedFile("mine/sub/theme.json"),
        try makeZip([ZipEntry(path: "mine/sub/theme.json", data: themeJSON(id: "mine"))]))
    try expectError(
        .unexpectedFile("other/preview.css"),
        try makeZip([theme(), ZipEntry(path: "other/preview.css", data: Data("a {}".utf8))]))
    try expectError(
        .unexpectedFile("other/"), try makeZip([theme(), ZipEntry(path: "other/", type: .directory)]))
}

@Test func rejectsDuplicateEntries() throws {
    try expectError(.duplicateEntry("mine/theme.json"), try makeZip([theme(), theme()]))
}

@Test func rejectsTooManyEntries() throws {
    var entries = [theme()]
    for index in 0..<ThemePackage.maxEntryCount { entries.append(ZipEntry(path: "mine/f\(index)", data: Data([1]))) }
    try expectError(.tooManyEntries, try makeZip(entries))
}

@Test func rejectsOversizedFilesAndZipBombs() throws {
    let big = Data(count: ThemeParser.maxSize + 1)
    try expectError(
        .fileTooLarge("mine/theme.json"),
        try makeZip([ZipEntry(path: "mine/theme.json", data: big)]))

    // 500 KiB of zeros compresses a thousand times: within the size limit, but not plausible CSS.
    let zeros = Data(count: 500 * 1024)
    let bomb = try makeZip([theme(), ZipEntry(path: "mine/preview.css", data: zeros, compress: true)])
    #expect(bomb.count < 4096)
    try expectError(.suspiciousCompression("mine/preview.css"), bomb)
}

@Test func rejectsADeclaredSizeSmallerThanTheRealOne() throws {
    // The entry declares 10 bytes in the central directory but holds a theme.json of a few hundred.
    var zip = try makeZip([ZipEntry(path: "theme.json", data: themeJSON(id: "mine"))])
    let text = themeJSON(id: "mine").count
    let marker = withUnsafeBytes(of: UInt32(text).littleEndian) { Array($0) }
    var replaced = 0
    var index = 0
    while index + 4 <= zip.count {
        if Array(zip[index..<index + 4]) == marker, replaced < 2 {
            zip.replaceSubrange(index..<index + 4, with: withUnsafeBytes(of: UInt32(10).littleEndian) { Array($0) })
            replaced += 1
        }
        index += 1
    }
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    // Whatever the reader does with the lying header, nothing invalid is installed.
    do {
        let loaded = try ThemePackage.import(data: zip, into: target)
        #expect(loaded.theme.id == "mine")
    } catch {
        #expect(error == .unreadableArchive || error == .fileTooLarge("theme.json"))
    }
}

@Test func rejectsAnEntryWhoseChecksumDoesNotMatch() throws {
    // The content is changed to another valid theme (same length, id "mind"), but the stored CRC32 is not.
    var zip = try makeZip([ZipEntry(path: "theme.json", data: themeJSON(id: "mine"))])
    let range = try #require(zip.range(of: Data(#""id": "mine""#.utf8)))
    zip.replaceSubrange(range, with: Data(#""id": "mind""#.utf8))
    try expectError(.corruptedEntry("theme.json"), zip)
}

@Test func replacesAThemeWithTheIdPrevious() throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    _ = try ThemePackage.import(data: try makeZip([theme("previous")]), into: target)
    let loaded = try ThemePackage.import(
        data: try makeZip([theme("previous"), ZipEntry(path: "previous/preview.css", data: Data("a {}".utf8))]),
        into: target, replacingExisting: true)
    #expect(loaded.previewCSS == "a {}")
    #expect(try ThemeLoader.load(directory: target.appendingPathComponent("previous")).previewCSS == "a {}")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["previous"])
}

@Test func rejectsMissingThemeFileAndInvalidThemes() throws {
    try expectError(.missingThemeFile, try makeZip([ZipEntry(path: "mine/preview.css", data: Data("a {}".utf8))]))
    try expectError(.unreadableArchive, Data("not a zip".utf8))
    try expectError(.unreadableArchive, Data())

    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    for entries in [
        [ZipEntry(path: "mine/theme.json", data: Data("{}".utf8))],
        [ZipEntry(path: "mine/theme.json", data: Data("nope".utf8))],
        [theme(), ZipEntry(path: "mine/preview.css", data: Data("</style><script>".utf8))],
        [ZipEntry(path: "mine/theme.json", data: themeJSON(id: "../x"))],
    ] {
        let zip = try makeZip(entries)
        do {
            _ = try ThemePackage.import(data: zip, into: target)
            Issue.record("expected an error")
        } catch {
            guard case .invalidTheme(let validation) = error else {
                Issue.record("\(error)")
                return
            }
            #expect(!validation.issues.isEmpty)
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
}

@Test func archiveFolderNameMustEqualTheId() throws {
    let zip = try makeZip([ZipEntry(path: "other/theme.json", data: themeJSON(id: "mine"))])
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    do {
        _ = try ThemePackage.import(data: zip, into: target)
        Issue.record("expected an error")
    } catch {
        guard case .invalidTheme(let validation) = error else {
            Issue.record("\(error)")
            return
        }
        #expect(validation.issues.first?.path == "id")
    }
}

@Test func rejectsAHugeArchiveFile() throws {
    let target = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: target) }
    let file = target.appendingPathComponent("big.note62theme")
    try Data(count: ThemePackage.maxArchiveSize + 1).write(to: file)
    #expect(throws: ThemePackageError.archiveTooLarge) { try ThemePackage.import(from: file, into: target) }
    #expect(throws: ThemePackageError.archiveTooLarge) {
        try ThemePackage.import(data: Data(count: ThemePackage.maxArchiveSize + 1), into: target)
    }
}

// MARK: Messages

@Test func errorsHaveReadableTranslatedMessages() {
    let errors: [ThemePackageError] = [
        .unreadableArchive, .archiveTooLarge, .tooManyEntries, .unsafePath("../a"), .symbolicLink("a"),
        .unexpectedFile("a"), .duplicateEntry("a"), .fileTooLarge("a"), .unpackedTooLarge,
        .suspiciousCompression("a"), .corruptedEntry("a"), .missingThemeFile,
        .invalidTheme(ThemeValidationError(message: "bad")), .idCollision("a"), .reservedID("a"), .fileSystem("a"),
    ]
    for error in errors {
        for language in Bundle.module.localizations {
            let text = error.localizedDescription(languages: [language])
            #expect(!text.contains("package.error."), "\(error) \(language)")
            #expect(!text.contains("%@"), "\(error) \(language)")
        }
    }
    #expect(
        ThemePackageError.idCollision("mine").localizedDescription(languages: ["cs"])
            == "Téma s identifikátorem \"mine\" už je nainstalované.")
    #expect(ThemePackageError.idCollision("mine").description.contains("already installed"))
}
