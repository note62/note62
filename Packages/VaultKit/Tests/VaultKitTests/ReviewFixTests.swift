import Foundation
import Testing

@testable import VaultKit

/// Regression tests for the Codex review of PR #36.
@Suite struct ReservedNameTests {
    @Test func reservedFoldersAreProtectedWhateverTheCase() throws {
        try withVault { vault, folder in
            for bad in [".NOTE62/vault.json", ".Note62/x.md", ".TRASH/a.md", ".Trash/a.md", ".note62"] {
                #expect(throws: VaultError.self, "path \(bad)") { try vault.writeNote("x", to: bad) }
            }
            #expect(throws: VaultError.self) { try vault.moveToTrash(".NOTE62") }
            #expect(throws: VaultError.self) { try vault.move(from: ".Note62", to: "x") }
            #expect(vault.isExcluded(".NOTE62/settings.json", isDirectory: false))
            // The manifest is untouched.
            let reopened = try Vault.open(at: folder.url)
            #expect(reopened.id == vault.id)
        }
    }

    @Test func builtInIgnoredNamesIgnoreCaseButUserPatternsDoNot() {
        let rules = IgnoreRules(patterns: ["Private"])
        #expect(rules.isIgnored(".GIT", isDirectory: true))
        #expect(rules.isIgnored("a/.ds_store", isDirectory: false))
        #expect(rules.isIgnored(".Trash", isDirectory: true))
        #expect(rules.isIgnored("Private", isDirectory: true))
        #expect(!rules.isIgnored("private", isDirectory: true))
    }

    @Test func rootAnchoredPatternsMatchOnlyAtTheRoot() {
        let rules = IgnoreRules(patterns: ["/Drafts", "/Archive/"])
        #expect(rules.isIgnored("Drafts", isDirectory: true))
        #expect(!rules.isIgnored("Notes/Drafts", isDirectory: true))
        #expect(rules.isIgnored("Archive", isDirectory: true))
        #expect(!rules.isIgnored("Archive", isDirectory: false))
        #expect(!rules.isIgnored("Notes/Archive", isDirectory: true))
        #expect(!rules.isIgnoredWithAncestors("Notes/Drafts/a.md", isDirectory: false))
        #expect(rules.isIgnoredWithAncestors("Drafts/a.md", isDirectory: false))
    }
}

@Suite struct OpenRaceTests {
    @Test func concurrentOpensAgreeOnOneVaultID() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let url = folder.url
        let count = 32
        let ids = IDBox()
        DispatchQueue.concurrentPerform(iterations: count) { _ in
            if let vault = try? Vault.open(at: url) { ids.add(vault.id) }
        }
        #expect(ids.all.count == count)
        #expect(Set(ids.all).count == 1)
        #expect(try Vault.open(at: url).id == ids.all.first)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(".note62"))
        #expect(names == ["vault.json"])
    }

    @Test func exclusiveCreateDoesNotReplaceAnExistingFile() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let url = folder.url.appendingPathComponent("f.json")
        #expect(try AtomicFile.createExclusively(Data("one".utf8), at: url))
        #expect(try !AtomicFile.createExclusively(Data("two".utf8), at: url))
        #expect(try String(bytes: Data(contentsOf: url), encoding: .utf8) == "one")
    }

    @Test func metadataSymbolicLinksAreRefused() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.symlink(".note62", to: outside.url.path)
        #expect(throws: VaultError.self) { try Vault.open(at: folder.url) }
        #expect(!outside.exists("vault.json"))

        let second = try TempFolder()
        defer { second.cleanup() }
        try second.mkdir(".note62")
        try outside.write("vault.json", "{}")
        try second.symlink(".note62/vault.json", to: outside.path("vault.json"))
        #expect(throws: VaultError.self) { try Vault.open(at: second.url) }
    }
}

private final class IDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [UUID] = []
    func add(_ id: UUID) {
        lock.lock()
        ids.append(id)
        lock.unlock()
    }
    var all: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return ids
    }
}

@Suite struct TrashAncestorTests {
    @Test func fileInTrashWithTheNameOfALaterFolderDoesNotBlockTrashing() throws {
        try withVault { vault, folder in
            try folder.write("Notes")
            #expect(try vault.moveToTrash("Notes") == ".trash/Notes")
            try folder.write("Notes/a.md", "hello\n")
            let trashed = try vault.moveToTrash("Notes/a.md")
            #expect(trashed == ".trash/Notes 2/a.md")
            #expect(folder.exists(".trash/Notes 2/a.md"))
            #expect(folder.exists(".trash/Notes"))
        }
    }

    @Test func nestedAncestorConflicts() throws {
        try withVault { vault, folder in
            try folder.write("a/b")
            _ = try vault.moveToTrash("a")
            try folder.write("a/b/c.md")
            #expect(try vault.moveToTrash("a/b/c.md") == ".trash/a/b 2/c.md")
        }
    }
}

@Suite struct ChangeSinkTests {
    @Test func closeFromInsideTheHandlerDoesNotDeadlock() {
        let box = SinkBox()
        let sink = ChangeSink { _ in box.sink?.close() }
        box.sink = sink
        sink.deliver([.rescan])
        sink.deliver([.rescan])  // closed: ignored
        #expect(Bool(true))
    }

    @Test func closeDoesNotWaitAndDropsQueuedBatches() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let calls = CounterBox()
        let sink = ChangeSink { _ in
            calls.increment()
            started.signal()
            release.wait()  // the handler is busy while close() is called
        }
        sink.deliver([.rescan])
        started.wait()
        sink.deliver([.changed("queued.md")])
        sink.close()  // returns although the handler is still running
        release.signal()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { drained.signal() }
        drained.wait()
        #expect(calls.value == 1)  // the queued batch never reached the handler
    }
}

private final class SinkBox: @unchecked Sendable {
    var sink: ChangeSink?
}

#if os(Linux)
@Suite struct InotifyDegradationTests {
    @Test func armFailureForANewFolderFallsBackToPolling() throws {
        try withVault { vault, folder in
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.05)
            watcher.armFailureForTesting = { $0 == "Limited" ? ENOSPC : nil }
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            try folder.mkdir("Limited")
            #expect(collector.waitFor(.rescan))
            #expect(collector.waitFor(.subtreeChanged("Limited")))
            #expect(watcher.isDegraded)
            // Not watched by inotify, but the polling fallback still reports edits inside it.
            try vault.writeNote("x", to: "Limited/a.md")
            #expect(collector.waitFor(.changed("Limited/a.md")))
        }
    }

    @Test func renamedRootReportsRescanAndRecovers() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let collector = ChangeCollector()
        let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.05)
        try watcher.start(collector.handler)
        defer { watcher.stop() }
        try FileManager.default.moveItem(atPath: parent.path("vault"), toPath: parent.path("moved"))
        #expect(collector.waitFor(.rescan))
        // While the folder is away the vault is refused (identity check), so nothing is reported from it.
        #expect(throws: VaultError.self) { try vault.scan() }
        // Putting the *same* folder back (same identity) recovers: the degraded polling resumes and reports it.
        try FileManager.default.moveItem(atPath: parent.path("moved"), toPath: parent.path("vault"))
        try parent.write("vault/new.md")
        #expect(collector.waitFor(.changed("new.md")))
        try vault.verifyRoot()
    }

    @Test func newFolderAtTheOldPathNeedsANewVaultAndWatcher() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let collector = ChangeCollector()
        let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.05)
        try watcher.start(collector.handler)
        defer { watcher.stop() }
        try FileManager.default.moveItem(atPath: parent.path("vault"), toPath: parent.path("moved"))
        #expect(collector.waitFor(.rescan))
        try parent.mkdir("vault")  // a different folder: new identity
        try parent.write("vault/other.md")
        #expect(throws: VaultError.vaultRootChanged(vault.rootURL.path)) { try vault.scan() }
        #expect(!collector.all.contains(.changed("other.md")))

        let reopened = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let freshCollector = ChangeCollector()
        let fresh = InotifyWatcher(vault: reopened, fallbackInterval: 0.05)
        try fresh.start(freshCollector.handler)
        defer { fresh.stop() }
        try reopened.writeNote("hello", to: "fresh.md")
        #expect(freshCollector.waitFor(.changed("fresh.md")))
    }
}
#endif

@Suite struct CaseFoldingTests {
    @Test func foldedNamesUseNFCAndLowercase() {
        #expect(VaultPath.folded(".NOTE62") == ".note62")
        #expect(VaultPath.folded("E\u{301}") == VaultPath.folded("\u{E9}"))
    }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
