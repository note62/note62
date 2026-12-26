import Foundation
import Testing

@testable import VaultKit

// MARK: (a) one folding for reserved names everywhere

@Suite struct ReservedNameFoldingTests {
    /// `ſ` (U+017F) folds to `s`: on a case-insensitive volume `.traſh` is `.trash`.
    private static let spellings = [
        ".traſh", ".TRASH", ".Trash", ".tra\u{200C}sh", ".note\u{200C}62", ".NOTE62", ".noTe62",
    ]

    @Test func treeIgnoreRulesIsExcludedAndResolveAgree() throws {
        try withVault { vault, folder in
            for spelling in Self.spellings {
                let isTrash = VaultPath.folded(spelling) == ".trash"
                #expect(vault.ignoreRules.isIgnored(spelling, isDirectory: true) == isTrash, "\(spelling)")
                #expect(vault.isExcluded(spelling + "/a.md", isDirectory: false), "\(spelling)")
                #expect(throws: VaultError.self, "\(spelling)") { try vault.url(for: spelling + "/a.md") }
                #expect(throws: VaultError.self, "\(spelling)") { try vault.writeNote("x", to: spelling + "/a.md") }
            }
            // A real folder with such a name is not part of the tree, whichever spelling it has.
            try folder.write("keep.md")
            try folder.write(".traſh/hidden.md")
            #expect(try vault.scan().files.map(\.path) == ["keep.md"])
        }
    }

    @Test func builtInNamesUseTheSameFoldingAsReservedFolders() {
        let rules = IgnoreRules.default
        for name in [".GIT", ".gIt", ".DS_STORE", ".ds_store", ".ds_ſtore", ".tra\u{200C}sh"] {
            #expect(rules.isIgnored(name, isDirectory: true), "\(name)")
        }
        #expect(!rules.isIgnored(".gitx", isDirectory: true))
    }
}

// MARK: (b) watcher failures never end in silence

@Suite struct InaccessibleSubtreeTests {
    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func automaticWatcherStillReportsEverythingWhenAFolderIsInaccessible() throws {
        try withVault { vault, folder in
            try folder.write("Open/a.md")
            try folder.write("Locked/b.md")
            chmod(folder.path("Locked"), 0o000)
            defer { chmod(folder.path("Locked"), 0o755) }
            let collector = ChangeCollector()
            let watcher = vault.makeWatcher(backend: .automatic)
            try watcher.start(collector.handler)  // must not throw, whatever backend ends up in use
            defer { watcher.stop() }
            try vault.writeNote("x", to: "Open/new.md")
            #expect(collector.waitFor(.changed("Open/new.md"), timeout: 20))
        }
    }
}

#if os(Linux)
@Suite struct InotifyFailureTests {
    @Test(arguments: [EACCES, ENOSPC, EMFILE, ELOOP, EIO])
    func armFailureOfASubfolderFailsStartSoThatTheCallerFallsBack(code: Int32) throws {
        try withVault { vault, folder in
            try folder.write("Sub/a.md")
            let watcher = InotifyWatcher(vault: vault)
            watcher.armFailureForTesting = { $0 == "Sub" ? code : nil }
            #expect(throws: VaultError.self) { try watcher.start { _ in } }
            #expect(watcher.watchCount == 0)  // nothing left armed after the failed start
        }
    }

    @Test(arguments: [ENOENT, ENOTDIR])
    func aFolderThatVanishedWhileWalkingIsSkipped(code: Int32) throws {
        try withVault { vault, folder in
            try folder.write("Gone/a.md")
            let watcher = InotifyWatcher(vault: vault)
            watcher.armFailureForTesting = { $0 == "Gone" ? code : nil }
            try watcher.start { _ in }
            watcher.stop()
        }
    }

    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func realUnreadableFolderFailsTheNativeStart() throws {
        try withVault { vault, folder in
            try folder.write("Locked/b.md")
            chmod(folder.path("Locked"), 0o000)
            defer { chmod(folder.path("Locked"), 0o755) }
            #expect(throws: VaultError.self) { try InotifyWatcher(vault: vault).start { _ in } }
        }
    }

    @Test func armFailureAtRuntimeDegradesAndReportsRescan() throws {
        try withVault { vault, folder in
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.05)
            watcher.armFailureForTesting = { $0 == "New" ? EACCES : nil }
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            try folder.mkdir("New")
            #expect(collector.waitFor(.rescan))
            #expect(watcher.isDegraded)
        }
    }

    @Test func readerFailureDegradesAndReportsRescan() throws {
        try withVault { vault, _ in
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.05)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            watcher.simulateReaderFailureForTesting()
            #expect(collector.waitFor(.rescan))
            #expect(watcher.isDegraded)
            try vault.writeNote("x", to: "after.md")
            #expect(collector.waitFor(.changed("after.md")))
        }
    }
}
#endif

// MARK: (c) + (d) links are taken names, and nothing is re-resolved by path at the moment of use

@Suite struct DescriptorAccessTests {
    @Test func openDirectoryRefusesALinkEvenWithoutAPriorCheck() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try withVault { vault, folder in
            try folder.mkdir("real")
            try folder.symlink("dir", to: outside.url.path)
            try folder.symlink("real/inner", to: outside.url.path)
            #expect(throws: VaultError.symbolicLink("dir/x")) {
                try vault.openDirectory(["dir"], create: true, path: "dir/x")
            }
            #expect(throws: VaultError.symbolicLink("real/inner/x")) {
                try vault.openDirectory(["real", "inner"], create: false, path: "real/inner/x")
            }
            try folder.write("file.md")
            #expect(throws: VaultError.invalidPath("file.md/x")) {
                try vault.openDirectory(["file.md"], create: false, path: "file.md/x")
            }
            let descriptor = try vault.openDirectory(["real"], create: false, path: "real")
            close(descriptor)
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.url.path).isEmpty)
        }
    }

    @Test func readFileDataRefusesLinksAndNonRegularFiles() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("secret.md", "secret\n")
        try withVault { vault, folder in
            try folder.symlink("note.md", to: outside.path("secret.md"))
            try folder.symlink("dir", to: outside.url.path)
            try folder.mkdir("folder")
            #expect(throws: VaultError.symbolicLink("note.md")) {
                try vault.readFileData(components: ["note.md"], path: "note.md")
            }
            #expect(throws: VaultError.symbolicLink("dir/secret.md")) {
                try vault.readFileData(components: ["dir", "secret.md"], path: "dir/secret.md")
            }
            #expect(throws: VaultError.invalidPath("folder")) {
                try vault.readFileData(components: ["folder"], path: "folder")
            }
        }
    }

    /// The window the path checks cannot close: the file name turns into a link right before the write. The
    /// write works relative to the folder descriptor, refuses to touch the link and leaves its target alone.
    @Test func atomicWriteNeverReplacesOrFollowsALinkThatAppearedMeanwhile() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("target.md", "keep\n")
        try withVault { vault, folder in
            try folder.symlink("note.md", to: outside.path("target.md"))
            let directory = try vault.openDirectory([], create: false, path: "note.md")
            defer { close(directory) }
            #expect(throws: VaultError.self) {
                try AtomicFile.write(Data("x".utf8), inDirectory: directory, name: "note.md", path: "note.md")
            }
            #expect(FileKind.of(path: folder.path("note.md")) == .symbolicLink)
            #expect(try String(bytes: outside.read("target.md"), encoding: .utf8) == "keep\n")
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test func settingsThroughALinkAreNotRead() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("settings.json", "{\"ignore\":[\"*.md\"]}")
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.mkdir(".note62")
        try folder.symlink(".note62/settings.json", to: outside.path("settings.json"))
        try folder.write("a.md")
        // Not followed, so the rules are not known: the vault does not open (#1321).
        #expect(throws: VaultError.unreadableSettings(".note62/settings.json")) {
            _ = try Vault.open(at: folder.url)
        }
    }
}
