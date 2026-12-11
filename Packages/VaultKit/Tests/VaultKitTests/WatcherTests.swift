import Foundation
import Testing

@testable import VaultKit

private let backends: [VaultWatchBackend] = [.automatic, .polling(interval: 0.05)]

/// Starts a watcher, runs `body`, stops it.
private func watching(
    _ vault: Vault, backend: VaultWatchBackend, _ body: (ChangeCollector) throws -> Void
) throws {
    let collector = ChangeCollector()
    let watcher = vault.makeWatcher(backend: backend)
    try watcher.start(collector.handler)
    defer { watcher.stop() }
    try body(collector)
}

@Suite struct WatcherTests {
    @Test(arguments: backends)
    func reportsCreateModifyAndDeleteOfFiles(backend: VaultWatchBackend) throws {
        try withVault { vault, folder in
            try watching(vault, backend: backend) { events in
                // Armed before the first write: nothing may be lost.
                try vault.writeNote("one", to: "Notes/a.md")
                // A new folder is reported as a subtree (its files may predate the watch); the rescan finds them.
                #expect(events.waitFor(.subtreeChanged("Notes")))
                #expect(try vault.scan(subtree: "Notes").files.map(\.path) == ["Notes/a.md"])
                try vault.writeNote("one more", to: "Notes/a.md")
                #expect(events.waitFor(.changed("Notes/a.md")))

                try vault.writeNote("two", to: "top.md")
                #expect(events.waitFor(.changed("top.md")))

                let before = events.all.filter { $0 == .changed("top.md") }.count
                try FileManager.default.removeItem(atPath: folder.path("top.md"))
                #expect(events.wait { $0.filter { $0 == .changed("top.md") }.count > before })
            }
        }
    }

    @Test(arguments: backends)
    func ignoredItemsAndMetadataProduceNoEvents(backend: VaultWatchBackend) throws {
        try withVault { vault, folder in
            try watching(vault, backend: backend) { events in
                try folder.write(".DS_Store")
                try folder.write(".git/HEAD")
                try folder.write(".trash/x.md")
                try folder.write(".note62/settings.json", "{}")
                try vault.writeNote("sentinel", to: "sentinel.md")
                #expect(events.waitFor(.changed("sentinel.md")))
                let paths = events.all.compactMap { change -> String? in
                    switch change {
                    case .changed(let path), .subtreeChanged(let path): return path
                    case .rescan: return nil
                    }
                }
                #expect(paths.allSatisfy { !$0.hasPrefix(".") && !$0.contains(TemporaryFile.prefix) })
            }
        }
    }

    @Test(arguments: backends)
    func folderMovedIntoTheVaultIsReportedAsSubtree(backend: VaultWatchBackend) throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("Imported/a.md")
        try outside.write("Imported/deep/b.md")
        try withVault { vault, folder in
            try watching(vault, backend: backend) { events in
                try FileManager.default.moveItem(atPath: outside.path("Imported"), toPath: folder.path("Imported"))
                #expect(events.waitFor(.subtreeChanged("Imported")))
                // The consumer's rescan finds every descendant, whatever the backend reported.
                let files = try vault.scan(subtree: "Imported").files.map(\.path).sorted()
                #expect(files == ["Imported/a.md", "Imported/deep/b.md"])

                // Files added later inside the moved folder (and its subfolders) are watched too.
                try vault.writeNote("late", to: "Imported/deep/late.md")
                #expect(events.waitFor(.changed("Imported/deep/late.md")))
            }
        }
    }

    @Test(arguments: backends)
    func renamedFolderReportsOldAndNewPath(backend: VaultWatchBackend) throws {
        try withVault { vault, folder in
            try folder.write("Old/a.md")
            try folder.write("Old/sub/b.md")
            try watching(vault, backend: backend) { events in
                try vault.move(from: "Old", to: "New")
                #expect(events.waitFor(.subtreeChanged("Old")))
                #expect(events.waitFor(.subtreeChanged("New")))

                // After the rename the watches follow the new path, not the stale old one.
                try vault.writeNote("x", to: "New/sub/c.md")
                #expect(events.waitFor(.changed("New/sub/c.md")))
                #expect(!events.all.contains(.changed("Old/sub/c.md")))
            }
        }
    }

    @Test(arguments: backends)
    func folderMovedOutOfTheVaultIsReported(backend: VaultWatchBackend) throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try withVault { vault, folder in
            try folder.write("Leaving/a.md")
            try watching(vault, backend: backend) { events in
                try FileManager.default.moveItem(atPath: folder.path("Leaving"), toPath: outside.path("Leaving"))
                #expect(events.waitFor(.subtreeChanged("Leaving")))
                #expect(try vault.scan(subtree: "Leaving").root == nil)

                // Writes outside the vault never reach the consumer.
                try outside.write("Leaving/b.md")
                try vault.writeNote("sentinel", to: "sentinel.md")
                #expect(events.waitFor(.changed("sentinel.md")))
                #expect(!events.all.contains(.changed("Leaving/b.md")))
            }
        }
    }

    @Test(arguments: backends)
    func symbolicLinksAreNotFollowed(backend: VaultWatchBackend) throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("secret.md")
        try withVault { vault, folder in
            try folder.write("real/a.md")
            // Created before start: a loop must not hang or duplicate the watch descriptors.
            try folder.symlink("loop", to: ".")
            try watching(vault, backend: backend) { events in
                try folder.symlink("linked", to: outside.url.path)
                try outside.write("later.md")
                try vault.writeNote("sentinel", to: "real/sentinel.md")
                #expect(events.waitFor(.changed("real/sentinel.md")))
                // A note replaced by a symbolic link is reported (so the consumer can drop it), never followed.
                try folder.write("note.md")
                #expect(events.waitFor(.changed("note.md")))
                let count = events.all.filter { $0 == .changed("note.md") }.count
                try FileManager.default.removeItem(atPath: folder.path("note.md"))
                try folder.symlink("note.md", to: outside.path("secret.md"))
                #expect(events.wait { $0.filter { $0 == .changed("note.md") }.count > count })

                let followed = events.all.contains { change in
                    switch change {
                    case .changed(let path), .subtreeChanged(let path):
                        return path.hasPrefix("loop/") || path.hasPrefix("linked/")
                    case .rescan: return false
                    }
                }
                #expect(!followed)
            }
        }
    }

    @Test(arguments: backends)
    func stoppedWatcherIsSilent(backend: VaultWatchBackend) throws {
        try withVault { vault, _ in
            let collector = ChangeCollector()
            let watcher = vault.makeWatcher(backend: backend)
            try watcher.start(collector.handler)
            watcher.stop()
            try vault.writeNote("x", to: "after.md")
            #expect(!collector.wait(timeout: 0.5) { !$0.isEmpty })
            watcher.stop()  // idempotent
        }
    }

    @Test func streamDeliversBatchesAndStopsWithTheTask() async throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let vault = try Vault.open(at: folder.url)
        let watcher = vault.makeWatcher(backend: .polling(interval: 0.05))
        let stream = try watcher.startStream()
        try vault.writeNote("x", to: "s.md")
        var seen = false
        for await batch in stream where batch.contains(.changed("s.md")) {
            seen = true
            break
        }
        #expect(seen)
        watcher.stop()
    }

    @Test func pollingReportsRescanWhenTheRootDisappears() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let vault = try Vault.open(at: folder.url)
        let collector = ChangeCollector()
        let watcher = vault.makeWatcher(backend: .polling(interval: 0.05))
        try watcher.start(collector.handler)
        defer { watcher.stop() }
        try FileManager.default.removeItem(at: folder.url)
        #expect(collector.waitFor(.rescan))
    }

    #if os(Linux)
    @Test func inotifyOverflowReArmsAndReportsRescan() throws {
        try withVault { vault, folder in
            try folder.write("Dir/a.md")
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            let before = watcher.watchCount
            watcher.simulateOverflowForTesting()
            #expect(collector.waitFor(.rescan))
            #expect(watcher.watchCount == before)
            try vault.writeNote("after", to: "Dir/b.md")
            #expect(collector.waitFor(.changed("Dir/b.md")))
        }
    }

    @Test func inotifyDoesNotDuplicateWatchesForLoops() throws {
        try withVault { vault, folder in
            try folder.write("Dir/a.md")
            try folder.symlink("loop", to: ".")
            try folder.symlink("Dir/up", to: "..")
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start { _ in }
            defer { watcher.stop() }
            #expect(watcher.watchCount == 2)  // root and Dir (.note62 is excluded)
        }
    }
    #endif
}

#if os(macOS)
import CoreServices

@Suite struct FSEventsMappingTests {
    private func map(_ path: String, _ flags: Int, _ vault: Vault) -> [VaultChange] {
        FSEventsWatcher.changes(
            path: vault.rootURL.path + "/" + path, flags: FSEventStreamEventFlags(flags),
            realRoot: vault.rootURL.path, vault: vault)
    }

    @Test func lostEventsBecomeRescan() throws {
        try withVault { vault, _ in
            for flag in [
                kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagRootChanged,
            ] {
                #expect(map("a/b.md", flag, vault) == [.rescan])
                #expect(map("", flag, vault) == [.rescan])
            }
        }
    }

    @Test func foldersAndFilesAreMappedByKind() throws {
        try withVault { vault, _ in
            let file = kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified
            #expect(map("a.md", file, vault) == [.changed("a.md")])
            let dirRenamed = kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemRenamed
            #expect(map("D", dirRenamed, vault) == [.subtreeChanged("D")])
            let dirTouched = kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemInodeMetaMod
            #expect(map("D", dirTouched, vault).isEmpty)
            let link = kFSEventStreamEventFlagItemIsSymlink | kFSEventStreamEventFlagItemCreated
            #expect(map("L", link, vault) == [.changed("L")])
            let kindChanged =
                kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsFile
                | kFSEventStreamEventFlagItemRemoved
            #expect(map("K", kindChanged, vault) == [.subtreeChanged("K"), .changed("K")])
        }
    }

    @Test func excludedAndForeignPathsAreDropped() throws {
        try withVault { vault, _ in
            let file = kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemCreated
            #expect(map(".git/HEAD", file, vault).isEmpty)
            #expect(map(".note62/vault.json", file, vault).isEmpty)
            #expect(map("x/.DS_Store", file, vault).isEmpty)
            #expect(
                FSEventsWatcher.changes(
                    path: "/somewhere/else/a.md", flags: FSEventStreamEventFlags(file),
                    realRoot: vault.rootURL.path, vault: vault
                ).isEmpty)
            #expect(map("", kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemModified, vault).isEmpty)
        }
    }

    @Test func rootPrefixIsComparedByComponentsAndNFCScalars() {
        #expect(FSEventsWatcher.relativePath("/v/a/b", root: "/v/a") == "b")
        #expect(FSEventsWatcher.relativePath("/v/ab/b", root: "/v/a") == nil)
        #expect(FSEventsWatcher.relativePath("/v/\u{E9}/x", root: "/v/e\u{301}") == "x")
        #expect(FSEventsWatcher.relativePath("/v/e\u{301}x", root: "/v/e") == nil)
        #expect(FSEventsWatcher.relativePath("/v", root: "/v") == "")
    }
}
#endif
