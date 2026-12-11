import Foundation
import Testing

@testable import VaultKit

/// Serialized: the move mode is a process-wide test hook.
@Suite(.serialized) struct AtomicMoveTests {
    private static let modes: [AtomicMove.Mode] = [.native, .withoutRenameFlags, .withoutRenameFlagsAndLinks]

    private func withMode<T>(_ mode: AtomicMove.Mode, _ body: () throws -> T) rethrows -> T {
        AtomicMove.modeBox.set(mode)
        defer { AtomicMove.modeBox.set(.native) }
        return try body()
    }

    private func race(_ vault: Vault, sources: [String], destination: String) -> (winners: Int, losers: [VaultError]) {
        let outcomes = OutcomeBox()
        DispatchQueue.concurrentPerform(iterations: sources.count) { index in
            do {
                try vault.move(from: sources[index], to: destination)
                outcomes.addWinner()
            } catch let error as VaultError {
                outcomes.add(error)
            } catch {
                outcomes.add(.io(path: sources[index], message: "\(error)"))
            }
        }
        return (outcomes.winners, outcomes.losers)
    }

    @Test(arguments: modes)
    func createFileNeverReplacesAndLeavesNoTemporaryFile(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            try withMode(mode) {
                try vault.createFile(Data([1]), at: "Notes/a.bin")
                #expect(throws: VaultError.alreadyExists("Notes/a.bin")) {
                    try vault.createFile(Data([2]), at: "Notes/a.bin")
                }
            }
            #expect(try folder.read("Notes/a.bin") == Data([1]))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path("Notes"))
            #expect(names == ["a.bin"])
        }
    }

    @Test(arguments: modes)
    func createFileRefusesALinkAtTheName(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try folder.symlink("dangling.bin", to: outside.path("target.bin"))
            _ = withMode(mode) {
                #expect(throws: VaultError.symbolicLink("dangling.bin")) {
                    try vault.createFile(Data([1]), at: "dangling.bin")
                }
            }
            #expect(!FileManager.default.fileExists(atPath: outside.path("target.bin")))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test(arguments: modes)
    func concurrentCreateFileHasExactlyOneWinner(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            let outcomes = OutcomeBox()
            _ = withMode(mode) {
                DispatchQueue.concurrentPerform(iterations: 16) { index in
                    do {
                        try vault.createFile(Data([UInt8(index)]), at: "race.bin")
                        outcomes.addWinner()
                    } catch let error as VaultError {
                        outcomes.add(error)
                    } catch {
                        outcomes.add(.io(path: "race.bin", message: "\(error)"))
                    }
                }
            }
            #expect(outcomes.winners == 1)
            #expect(outcomes.losers.count == 15)
            let content = try folder.read("race.bin")
            #expect(content.count == 1)
        }
    }

    @Test(arguments: modes)
    func concurrentFileMovesToOneDestinationLoseNothing(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            let sources = (0..<32).map { "src\($0).md" }
            for (index, name) in sources.enumerated() { try folder.write(name, "note \(index)\n") }
            let result = withMode(mode) { race(vault, sources: sources, destination: "dest.md") }
            #expect(result.winners == 1)
            #expect(result.losers.count == 31)
            #expect(
                result.losers.allSatisfy { if case .alreadyExists = $0 { true } else { false } }, "\(result.losers)")
            // Every note still exists exactly once: 31 sources stayed, one is the destination.
            let remaining = sources.filter { folder.exists($0) }
            #expect(remaining.count == 31)
            #expect(folder.exists("dest.md"))
            let contents = try remaining.map { try String(bytes: folder.read($0), encoding: .utf8) ?? "" }
            let winner = try String(bytes: folder.read("dest.md"), encoding: .utf8) ?? ""
            #expect(Set(contents + [winner]).count == 32)
        }
    }

    @Test(arguments: modes)
    func concurrentFolderMovesToOneDestinationLoseNothing(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            let sources = (0..<32).map { "dir\($0)" }
            for name in sources { try folder.write("\(name)/inside.md", "\(name)\n") }
            let result = withMode(mode) { race(vault, sources: sources, destination: "target") }
            #expect(result.winners == 1)
            #expect(
                result.losers.allSatisfy { if case .alreadyExists = $0 { true } else { false } }, "\(result.losers)")
            #expect(sources.filter { folder.exists($0) }.count == 31)
            #expect(folder.exists("target/inside.md"))
        }
    }

    @Test(arguments: modes)
    func concurrentTrashingOfSameNamedItemsKeepsEveryone(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            // 16 rounds of: same name, trashed from many threads at once; every trashed copy must survive.
            let results = TrashedBox()
            for round in 0..<4 {
                let names = (0..<8).map { "n\($0).md" }
                for name in names { try folder.write("\(round)/\(name)", "\(round)-\(name)\n") }
                withMode(mode) {
                    DispatchQueue.concurrentPerform(iterations: names.count) { index in
                        if let target = try? vault.moveToTrash("\(round)/\(names[index])") { results.add(target) }
                    }
                }
            }
            #expect(results.all.count == 32)
            #expect(Set(results.all).count == 32)  // no two moves chose (and replaced) the same trash path
            #expect(results.all.allSatisfy { folder.exists($0) })
        }
    }

    @Test(arguments: modes)
    func losingMoveKeepsItsSourceAndReportsAlreadyExists(mode: AtomicMove.Mode) throws {
        try withVault { vault, folder in
            try folder.write("a.md", "a\n")
            try folder.write("b.md", "b\n")
            withMode(mode) {
                #expect(throws: VaultError.alreadyExists("b.md")) { try vault.move(from: "a.md", to: "b.md") }
            }
            #expect(try vault.readNote(at: "a.md") == "a\n")
            #expect(try vault.readNote(at: "b.md") == "b\n")
        }
    }
}

extension AtomicMove.Mode: CustomTestStringConvertible {
    public var testDescription: String {
        switch self {
        case .native: "native"
        case .withoutRenameFlags: "withoutRenameFlags"
        case .withoutRenameFlagsAndLinks: "withoutRenameFlagsAndLinks"
        }
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var winnerCount = 0
    private var failures: [VaultError] = []

    func addWinner() {
        lock.lock()
        winnerCount += 1
        lock.unlock()
    }

    func add(_ error: VaultError) {
        lock.lock()
        failures.append(error)
        lock.unlock()
    }

    var winners: Int {
        lock.lock()
        defer { lock.unlock() }
        return winnerCount
    }

    var losers: [VaultError] {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }
}

private final class TrashedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [String] = []

    func add(_ target: String) {
        lock.lock()
        targets.append(target)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return targets
    }
}

@Suite struct RootHandleTests {
    /// The open descriptor pins the original inode, so deleting and recreating the folder can never produce a
    /// folder that passes the identity check, however often the file system would recycle inode numbers.
    @Test func recreatedRootNeverMatchesTheOpenedOne() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        for round in 0..<100 {
            try FileManager.default.removeItem(atPath: parent.path("vault"))
            try parent.mkdir("vault")
            #expect(throws: VaultError.self, "round \(round)") { try vault.verifyRoot() }
        }
    }

    @Test func copiesOfAVaultShareTheDescriptor() throws {
        try withVault { vault, _ in
            let copy = vault
            #expect(copy.rootHandle === vault.rootHandle)
            try copy.verifyRoot()
        }
    }
}

#if os(Linux)
@Suite struct InotifyExchangeTests {
    /// `RENAME_EXCHANGE` swaps two folders atomically; both must stay watched under their new paths.
    @Test func exchangedFoldersStayWatchedUnderTheirNewPaths() throws {
        try withVault { vault, folder in
            try folder.write("A/a.md")
            try folder.write("B/b.md")
            guard let renameat2 = LinuxRenameAt2.shared,
                renameat2.call(AT_FDCWD, folder.path("A"), AT_FDCWD, folder.path("B"), 2) == 0  // RENAME_EXCHANGE
            else { return }  // exchange not supported here: nothing to test
            // Undo it so that the watcher starts from a known layout, then exchange again while watching.
            #expect(renameat2.call(AT_FDCWD, folder.path("A"), AT_FDCWD, folder.path("B"), 2) == 0)

            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            #expect(renameat2.call(AT_FDCWD, folder.path("A"), AT_FDCWD, folder.path("B"), 2) == 0)
            #expect(collector.waitFor(.subtreeChanged("A")))
            #expect(collector.waitFor(.subtreeChanged("B")))
            // After the swap A holds the old B content and vice versa; new files in either must be reported.
            #expect(folder.exists("A/b.md") && folder.exists("B/a.md"))
            try vault.writeNote("x", to: "A/new-a.md")
            try vault.writeNote("y", to: "B/new-b.md")
            #expect(collector.waitFor(.changed("A/new-a.md")))
            #expect(collector.waitFor(.changed("B/new-b.md")))
            #expect(watcher.watchCount == 3)  // root, A and B
        }
    }
}
#endif
