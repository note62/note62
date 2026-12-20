import Foundation
import PreviewKit
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// The CSS snippets of a vault (#995): discovery and order, the rules that refuse a snippet, the switches per vault
/// and the order after the CSS of the theme.
@MainActor
@Suite struct CSSSnippetsTests {
    private func makeFolder(_ files: [String: String] = [:]) throws -> TempFolder {
        let folder = try TempFolder()
        for (name, text) in files { try folder.write(".note62/snippets/\(name)", text) }
        return folder
    }

    // MARK: discovery

    @Test func aVaultWithoutTheFolderHasNoSnippets() throws {
        let folder = try TempFolder()
        #expect(CSSSnippets.discover(in: folder.url).isEmpty)
        try folder.write(".note62/vault.json", "{}")
        #expect(CSSSnippets.discover(in: folder.url).isEmpty)
    }

    @Test func snippetsComeInFileNameOrderAndOnlyCSSFiles() throws {
        let folder = try makeFolder([
            "b.css": "b{}", "A.css": "a{}", "a2.CSS": "a2{}", "10.css": "t{}", "notes.txt": "x", ".hidden.css": "h{}",
        ])
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent(".note62/snippets/dir.css"), withIntermediateDirectories: true)
        let found = CSSSnippets.discover(in: folder.url)
        #expect(found.map(\.name) == ["10.css", "A.css", "a2.CSS", "b.css"])
        #expect(found.allSatisfy { $0.rejection == nil && $0.css != nil })
    }

    @Test func aSymbolicLinkIsNotFollowed() throws {
        let outside = try TempFolder()
        try outside.write("secret.css", "secret{}")
        let folder = try makeFolder(["real.css": "real{}"])
        try FileManager.default.createSymbolicLink(
            at: folder.url.appendingPathComponent(".note62/snippets/link.css"),
            withDestinationURL: outside.url.appendingPathComponent("secret.css"))
        #expect(CSSSnippets.discover(in: folder.url).map(\.name) == ["real.css"])
        // the folder itself as a link
        let linked = try TempFolder()
        try FileManager.default.createDirectory(
            at: linked.url.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        try outside.write("x.css", "x{}")
        try FileManager.default.createSymbolicLink(
            at: linked.url.appendingPathComponent(".note62/snippets"), withDestinationURL: outside.url)
        #expect(CSSSnippets.discover(in: linked.url).isEmpty)
    }

    // MARK: rejection

    @Test func aSnippetThatBreaksTheRulesIsRefusedWithAReason() throws {
        let folder = try makeFolder([
            "closes.css": "a{} </STYLE><script>alert(1)</script>",
            "large.css": String(repeating: "a", count: CSSSnippets.maxBytes + 1),
            "limit.css": String(repeating: "a", count: CSSSnippets.maxBytes),
            "ok.css": "p{}",
        ])
        try folder.writeBytes(".note62/snippets/binary.css", [0xFF, 0xFE, 0x00, 0x80])
        let byName = Dictionary(uniqueKeysWithValues: CSSSnippets.discover(in: folder.url).map { ($0.name, $0) })
        #expect(byName["closes.css"]?.rejection == .closesStyle && byName["closes.css"]?.css == nil)
        #expect(byName["large.css"]?.rejection == .tooLarge && byName["large.css"]?.css == nil)
        #expect(byName["binary.css"]?.rejection == .unreadable)
        #expect(byName["limit.css"]?.rejection == nil)
        #expect(byName["ok.css"]?.css == "p{}")
    }

    @Test func theTotalLimitRefusesTheSnippetThatDoesNotFit() {
        let big = String(repeating: "a", count: CSSSnippets.maxTotalBytes / 2 - 1)
        let snippets = ["a.css", "b.css", "c.css", "d.css"].map { CSSSnippet(name: $0, css: big, rejection: nil) }
        let resolved = CSSSnippets.resolve(snippets, enabled: ["a.css", "b.css", "c.css"])
        #expect(resolved.states.map(\.rejection) == [nil, nil, .totalTooLarge, nil])
        #expect(resolved.css == big + "\n" + big)
        // a snippet that is off shows no problem and uses no room
        let off = CSSSnippets.resolve(snippets, enabled: ["a.css", "c.css"])
        #expect(off.states.map(\.rejection) == [nil, nil, nil, nil])
        #expect(off.css.utf8.count <= CSSSnippets.maxTotalBytes)
    }

    @Test func offSnippetsAddNothingAndTheOnesThatAreOnKeepTheOrder() {
        let snippets = [
            CSSSnippet(name: "a.css", css: "a{}", rejection: nil),
            CSSSnippet(name: "b.css", css: nil, rejection: .closesStyle),
            CSSSnippet(name: "c.css", css: "c{}", rejection: nil),
        ]
        #expect(CSSSnippets.resolve(snippets, enabled: []).css.isEmpty)
        let resolved = CSSSnippets.resolve(snippets, enabled: ["c.css", "b.css", "a.css", "gone.css"])
        #expect(resolved.css == "a{}\nc{}")
        #expect(resolved.states.map(\.rejection) == [nil, .closesStyle, nil])
        #expect(resolved.states.map(\.isEnabled) == [true, true, true])
        // a refused snippet that is off shows no reason
        #expect(CSSSnippets.resolve(snippets, enabled: ["a.css"]).states[1].rejection == nil)
    }

    // MARK: the session

    private func open(_ folder: TempFolder, _ defaults: UserDefaults) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1), preferences: defaults)
        await session.start()
        return session
    }

    @Test func aNewSnippetIsOffAndTheSwitchIsPerVault() async throws {
        let scratch = TestDefaults("snippets")
        let first = try makeFolder(["a.css": "a{}", "b.css": "b{}"])
        let second = try makeFolder(["a.css": "other{}"])
        let one = try await open(first, scratch.defaults)
        let two = try await open(second, scratch.defaults)
        defer {
            one.stop()
            two.stop()
        }
        #expect(await eventually { one.snippetStates.count == 2 && two.snippetStates.count == 1 })
        #expect(one.snippetCSS.isEmpty && one.snippetStates.allSatisfy { !$0.isEnabled })
        let before = one.snippetRevision
        one.setSnippet("b.css", enabled: true)
        #expect(await eventually { one.snippetCSS == "b{}" })
        #expect(one.snippetRevision > before)
        #expect(one.snippetStates.map(\.isEnabled) == [false, true])
        // the other vault has a file of the same name: still off
        two.refreshSnippets()
        try await Task.sleep(for: .milliseconds(300))
        #expect(two.snippetCSS.isEmpty && !two.enabledSnippetNames.contains("b.css"))
        // and the choice stays for the next session of the vault
        one.stop()
        let again = try await open(first, scratch.defaults)
        defer { again.stop() }
        #expect(await eventually { again.snippetCSS == "b{}" })
        again.setSnippet("b.css", enabled: false)
        #expect(await eventually { again.snippetCSS.isEmpty })
    }

    @Test func aChangedFileIsPickedUpByReload() async throws {
        let scratch = TestDefaults("snippets-reload")
        let folder = try makeFolder(["a.css": "a{}"])
        let session = try await open(folder, scratch.defaults)
        defer { session.stop() }
        #expect(await eventually { session.snippetStates.count == 1 })
        session.setSnippet("a.css", enabled: true)
        #expect(await eventually { session.snippetCSS == "a{}" })
        try folder.write(".note62/snippets/a.css", "changed{}")
        try folder.write(".note62/snippets/c.css", "c{}")
        session.refreshSnippets()
        #expect(await eventually { session.snippetCSS == "changed{}" && session.snippetStates.count == 2 })
        try folder.remove(".note62/snippets/a.css")
        session.refreshSnippets()
        #expect(
            await eventually { session.snippetCSS.isEmpty && session.snippetStates.map(\.snippet.name) == ["c.css"] })
    }

    @Test func theFolderIsMadeWhenItIsMissing() async throws {
        let folder = try TempFolder()
        let session = try await open(folder, TestDefaults("snippets-folder").defaults)
        defer { session.stop() }
        let url = try #require(session.snippetsFolder())
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(session.snippetsFolder() == url)
    }

    // MARK: the preview

    @Test func snippetsApplyAfterTheCSSOfTheTheme() {
        var active = ActiveTheme(
            theme: .note62, appearance: .light, accent: nil, options: [:], previewCSS: "#content { color: red; }")
        let theme = active.previewTheme(css: ":root { --n62-text: #111; }", snippets: "h2 { color: blue; }")
        #expect(theme.customCSS == "#content { color: red; }\nh2 { color: blue; }")
        // a built-in theme has no preview.css; the snippets still apply
        active.previewCSS = nil
        #expect(active.previewTheme(css: "", snippets: "h2 { color: blue; }").customCSS == "h2 { color: blue; }")
        #expect(active.previewTheme(css: "", snippets: nil).customCSS.isEmpty)
    }
}
