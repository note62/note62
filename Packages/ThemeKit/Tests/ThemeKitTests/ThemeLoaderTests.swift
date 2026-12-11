import Foundation
import Testing

@testable import ThemeKit

private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("themekit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func themeText(id: String) -> String {
    String(bytes: themeJSON(id: id), encoding: .utf8) ?? ""
}

@Test func loadsAThemeFolderWithPreviewCSS() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(themeText(id: "mine"), to: root.appendingPathComponent("mine/theme.json"))
    try write("h1 { color: red }", to: root.appendingPathComponent("mine/preview.css"))
    let loaded = try ThemeLoader.load(directory: root.appendingPathComponent("mine"))
    #expect(loaded.theme.id == "mine")
    #expect(loaded.previewCSS == "h1 { color: red }")
}

@Test func previewCSSIsOptional() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(themeText(id: "mine"), to: root.appendingPathComponent("mine/theme.json"))
    #expect(try ThemeLoader.load(directory: root.appendingPathComponent("mine")).previewCSS == nil)
}

@Test func folderNameMustEqualTheId() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(themeText(id: "other"), to: root.appendingPathComponent("mine/theme.json"))
    do {
        _ = try ThemeLoader.load(directory: root.appendingPathComponent("mine"))
        Issue.record("expected an error")
    } catch {
        #expect(error.issues.first?.path == "id")
    }
}

@Test func reportsMissingFilesAndBadCSS() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(throws: ThemeValidationError.self) { try ThemeLoader.load(directory: root.appendingPathComponent("nope")) }
    try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
    #expect(throws: ThemeValidationError.self) { try ThemeLoader.load(directory: root.appendingPathComponent("empty")) }

    try write(themeText(id: "bad"), to: root.appendingPathComponent("bad/theme.json"))
    try write("a { } </STYLE><script>", to: root.appendingPathComponent("bad/preview.css"))
    do {
        _ = try ThemeLoader.load(directory: root.appendingPathComponent("bad"))
        Issue.record("expected an error")
    } catch {
        #expect(error.issues.first?.message.contains("</style") == true)
    }
    try Data([0xFF, 0xFE, 0x00]).write(to: root.appendingPathComponent("bad/preview.css"))
    #expect(throws: ThemeValidationError.self) { try ThemeLoader.load(directory: root.appendingPathComponent("bad")) }
}

@Test func limitsTheSizeOfFiles() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(themeText(id: "big"), to: root.appendingPathComponent("big/theme.json"))
    try Data(repeating: 0x20, count: ThemeLoader.maxPreviewCSSSize + 1).write(
        to: root.appendingPathComponent("big/preview.css"))
    do {
        _ = try ThemeLoader.load(directory: root.appendingPathComponent("big"))
        Issue.record("expected an error")
    } catch {
        #expect(error.issues.first?.message.contains("too large") == true)
    }
}

@Test func doesNotFollowSymbolicLinks() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(themeText(id: "link"), to: root.appendingPathComponent("outside.json"))
    let folder = root.appendingPathComponent("link")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        at: folder.appendingPathComponent("theme.json"), withDestinationURL: root.appendingPathComponent("outside.json")
    )
    #expect(throws: ThemeValidationError.self) { try ThemeLoader.load(directory: folder) }
}

@Test func loadsAllThemesInAlphabeticalOrderAndCollectsFailures() throws {
    let root = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    for id in ["zeta", "alpha"] { try write(themeText(id: id), to: root.appendingPathComponent("\(id)/theme.json")) }
    try write("{", to: root.appendingPathComponent("broken/theme.json"))
    try write("x", to: root.appendingPathComponent("notes.txt"))
    try write(themeText(id: "hidden"), to: root.appendingPathComponent(".hidden/theme.json"))
    let result = ThemeLoader.loadAll(in: root)
    #expect(result.themes.map(\.theme.id) == ["alpha", "zeta"])
    #expect(result.failures.map(\.folder) == ["broken"])
    #expect(ThemeLoader.loadAll(in: root.appendingPathComponent("missing")).themes.isEmpty)
}
