import Foundation
import Testing

@testable import VaultKit

/// Serialized: the `fsync` hook is process wide.
@Suite(.serialized) struct SafeWriteTests {
    private func withFsync<T>(
        in folder: TempFolder, _ replacement: @escaping @Sendable (Int32) -> Int32, body: () throws -> T
    ) rethrows -> T {
        AtomicFile.fsyncHook.set(prefix: folder.url.path, replacement)
        defer { AtomicFile.fsyncHook.set(prefix: folder.url.path, nil) }
        return try body()
    }

    @Test(arguments: [EIO, ENOSPC])
    func failingFsyncAbortsTheWriteAndKeepsTheOldNote(code: Int32) throws {
        try withVault { vault, folder in
            try vault.writeNote("original", to: "a.md")
            let failing: @Sendable (Int32) -> Int32 = { _ in
                errno = code
                return -1
            }
            withFsync(in: folder, failing) {
                #expect(throws: VaultError.self) { try vault.writeNote("replacement", to: "a.md") }
                #expect(throws: VaultError.self) { try vault.writeNote("brand new", to: "new.md") }
            }
            #expect(try vault.readNote(at: "a.md") == "original\n")
            #expect(!folder.exists("new.md"))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test func temporaryFileIsPrivateWhileItIsBeingWritten() throws {
        try withVault { vault, folder in
            try vault.writeNote("original", to: "a.md")
            chmod(folder.path("a.md"), 0o644)
            let seen = ModeBox()
            let recording: @Sendable (Int32) -> Int32 = { descriptor in
                var info = stat()
                if fstat(descriptor, &info) == 0 { seen.add(UInt32(info.st_mode) & 0o777) }
                return fsync(descriptor)
            }
            withFsync(in: folder, recording) {
                _ = try? vault.writeNote("replacement", to: "a.md")
                _ = try? vault.writeNote("new file", to: "b.md")
            }
            // The replacement of an existing note exists with 0600 only until the final chmod, whatever the
            // original mode is. A brand new file gets the default mode, trimmed by the umask (never wider).
            #expect(seen.all.count == 2)
            #expect(seen.all.first == 0o600)
            #expect(seen.all.last.map { $0 & ~0o666 == 0 } == true)
            let mode = try FileManager.default.attributesOfItem(atPath: folder.path("a.md"))[.posixPermissions]
            #expect((mode as? NSNumber)?.intValue == 0o644)
        }
    }
}

private final class ModeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var modes: [UInt32] = []

    func add(_ mode: UInt32) {
        lock.lock()
        modes.append(mode)
        lock.unlock()
    }

    var all: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return modes
    }
}

@Suite struct HardLinkMoveTests {
    @Test func movingOntoAnotherNameOfTheSameInodeIsAlreadyExists() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "shared\n")
            #expect(link(folder.path("a.md"), folder.path("b.md")) == 0)
            #expect(throws: VaultError.alreadyExists("b.md")) { try vault.move(from: "a.md", to: "b.md") }
            #expect(throws: VaultError.alreadyExists("a.md")) { try vault.move(from: "b.md", to: "a.md") }
            #expect(folder.exists("a.md") && folder.exists("b.md"))
        }
    }

    @Test func moveOntoItselfIsRefused() throws {
        try withVault { vault, folder in
            try folder.write("a.md")
            #expect(throws: VaultError.invalidPath("a.md")) { try vault.move(from: "a.md", to: "a.md") }
            #expect(folder.exists("a.md"))
        }
    }
}

@Suite struct SubtreeSpellingTests {
    private static let spellings: [@Sendable (String) -> String] = [
        { $0 }, { $0 + "/" }, { $0 + "//" }, { "/" + $0 }, { $0.replacingOccurrences(of: "/", with: "//") },
        { "/" + $0 + "/" },
    ]

    @Test func everySpellingOfASubtreeYieldsCanonicalReadablePaths() throws {
        try withVault { vault, folder in
            try folder.write("sub/a.md", "a\n")
            try folder.write("sub/deep/b.md", "b\n")
            try folder.write("sub/deep/er/c.png", "png")
            for spelling in Self.spellings {
                for subtree in ["sub", "sub/deep", "sub/deep/er"] {
                    let tree = try vault.scan(subtree: spelling(subtree))
                    #expect(tree.root?.path == subtree)
                    #expect(!tree.files.isEmpty)
                    for node in tree.files {
                        #expect(!node.path.contains("//") && !node.path.hasSuffix("/"), "\(node.path)")
                        _ = try vault.readNote(at: node.path)
                    }
                }
            }
            #expect(try vault.scan(subtree: "/").root?.path == "")
            #expect(throws: VaultError.self) { try vault.scan(subtree: "sub/../..") }
            #expect(throws: VaultError.self) { try vault.scan(subtree: "./sub") }
        }
    }

    /// Property: whatever the tree and the way the subtree is written, every path `scan` returns can be read.
    @Test func everyPathReturnedByScanCanBeRead() throws {
        var generator = SplitMix(seed: 0x5CA7)
        for _ in 0..<15 {
            try withVault { vault, folder in
                var folders = [""]
                for index in 0..<Int.random(in: 3...12, using: &generator) {
                    let parent = folders.randomElement(using: &generator) ?? ""
                    let name = ["Dir", "Úkoly", "e\u{301}x", "a b"].randomElement(using: &generator) ?? "d"
                    let path = VaultPath.join(parent, "\(name)\(index)")
                    try folder.mkdir(path)
                    folders.append(path)
                    try folder.write(VaultPath.join(path, "n\(index).md"), "note \(index)\n")
                }
                for subtree in folders {
                    let spelling = Self.spellings.randomElement(using: &generator) ?? { $0 }
                    let tree = try vault.scan(subtree: subtree.isEmpty ? "" : spelling(subtree), verifyNotes: true)
                    for node in tree.files {
                        #expect(try vault.readNote(at: node.path).hasPrefix("note"), "\(node.path)")
                    }
                    #expect(tree.issues.isEmpty)
                }
                for node in try vault.scan().files { _ = try vault.readNote(at: node.path) }
            }
        }
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

#if os(Linux)
@Suite struct InotifyModifyTests {
    /// Writes through a descriptor that stays open produce no `IN_CLOSE_WRITE`; `IN_MODIFY` reports them.
    @Test func writesThroughAnOpenDescriptorAreReported() throws {
        try withVault { vault, folder in
            try folder.write("log.md", "start\n")
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: folder.path("log.md")))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more\n".utf8))  // no close yet
            #expect(collector.waitFor(.changed("log.md")))
        }
    }

    @Test func aStreamOfWritesIsCoalesced() throws {
        try withVault { vault, folder in
            try folder.write("log.md", "start\n")
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: folder.path("log.md")))
            try handle.seekToEnd()
            for _ in 0..<2000 { try handle.write(contentsOf: Data("x\n".utf8)) }
            try handle.close()
            #expect(collector.waitFor(.changed("log.md")))
            // Far fewer deliveries than writes (every batch holds at most one event per file).
            #expect(collector.all.filter { $0 == .changed("log.md") }.count < 2000)
        }
    }
}
#endif

@Suite struct UmaskTests {
    /// Writing must neither change the process umask nor depend on it being changed: with umask 077 no new note
    /// is readable by group or others, however many threads write at once.
    @Test func concurrentWritesRespectTheUmaskAndNeverChangeIt() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let vault = try Vault.open(at: folder.url)
        let original = umask(0o077)
        defer { umask(original) }
        DispatchQueue.concurrentPerform(iterations: 32) { thread in
            for note in 0..<40 { _ = try? vault.writeNote("note \(thread)-\(note)", to: "t\(thread)/n\(note).md") }
        }
        let tree = try vault.scan()
        #expect(tree.notes.count == 32 * 40)
        for node in tree.notes {
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path(node.path))
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
            #expect(mode & 0o077 == 0, "\(node.path) has mode \(String(mode, radix: 8))")
        }
        #expect(umask(0o077) == 0o077)  // unchanged by VaultKit
    }
}
