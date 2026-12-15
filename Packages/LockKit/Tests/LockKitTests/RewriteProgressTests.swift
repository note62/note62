import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// The per-note progress of the deferred rewrites, kept in the acknowledgement file of the device (docs/16).
@Suite struct RewriteProgressTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Fixture {
        var storage: LockJournalStorage
        var records: [LockJournalRecord]
        var root: URL
    }

    private func storage(with records: Int = 1) throws -> Fixture {
        let root = try Fixtures.temporaryDirectory()
        let storage = LockJournalStorage(vaultRoot: root)
        let all = try (0..<records).map { index in
            try LockJournalRecord.rewrite(
                [.init(from: "A\(index).md", to: "B\(index).md")], device: "mac-1",
                time: base.addingTimeInterval(Double(index)))
        }
        for record in all { try storage.append(record) }
        return Fixture(storage: storage, records: all, root: root)
    }

    @Test func aStampTellsWhetherTheRecordIsInTheNote() {
        let changed = LockRewriteStamp(before: "aa", after: "bb")
        #expect(!changed.isApplied(toNoteWithHash: "aa"), "the note is still the one that was read")
        #expect(changed.isApplied(toNoteWithHash: "bb"))
        #expect(!changed.isApplied(toNoteWithHash: "cc"), "neither the one that was read nor the one that was written")
        let unchanged = LockRewriteStamp(before: "aa", after: "aa")
        #expect(unchanged.isApplied(toNoteWithHash: "aa"))
        #expect(!unchanged.isApplied(toNoteWithHash: "cc"), "another device saved its own version, with a new link")
    }

    @Test func progressIsKeptWithTheAcknowledgementAndSeenFromAllDevices() throws {
        let fixture = try storage(with: 2)
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        try storage.acknowledge([records[0].id], device: "mac-1")
        try storage.recordRewriteProgress([records[1].id: ["Secret.md.n62lock": stamp]], device: "mac-2")

        let progress = storage.rewriteProgress()
        #expect(progress[records[0].id]?["Secret.md.n62lock"] == [stamp])
        #expect(progress[records[1].id]?["Secret.md.n62lock"] == [stamp])
        #expect(storage.acknowledged(by: "mac-1") == [records[0].id], "the acknowledgement is not lost")
    }

    /// A record that cannot be read for a while (a partial download, a damaged file) is not taken for a gone one: its
    /// stamps stay through a save that carries others over and through an acknowledgement.
    @Test func progressOfARecordThatCannotBeReadIsKept() throws {
        let fixture = try storage(with: 2)
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        try storage.acknowledge([records[0].id], device: "mac-1")
        let file = storage.directory.appendingPathComponent(LockJournalStorage.fileName(for: records[0]))
        let original = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)

        try storage.recordRewriteProgress([records[1].id: ["Other.md.n62lock": stamp]], device: "mac-1")
        try storage.acknowledge([records[1].id], device: "mac-1")
        try original.write(to: file)

        let progress = storage.rewriteProgress()
        #expect(progress[records[0].id]?["Secret.md.n62lock"] == [stamp])
        #expect(progress[records[1].id]?["Other.md.n62lock"] == [stamp])
        #expect(storage.acknowledged(by: "mac-1") == Set(records.map(\.id)))
    }

    /// An acknowledgement and stamps written at the same time (a pass acknowledges while an editor save carries stamps
    /// over) both stay: the file is read, merged and written by one of them at a time.
    @Test func anAcknowledgementAndStampsWrittenAtTheSameTimeBothStay() throws {
        let fixture = try storage(with: 40)
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        DispatchQueue.concurrentPerform(iterations: records.count * 2) { index in
            let record = records[index / 2]
            if index.isMultiple(of: 2) {
                try? storage.acknowledge([record.id], device: "mac-1")
            } else {
                try? storage.recordRewriteProgress([record.id: ["Secret.md.n62lock": stamp]], device: "mac-1")
            }
        }
        #expect(storage.acknowledged(by: "mac-1") == Set(records.map(\.id)))
        #expect(storage.rewriteProgress().keys.sorted() == records.map(\.id).sorted())
    }

    @Test func progressOfARecordThatIsGoneIsDropped() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        try storage.recordRewriteProgress(["not-a-record": ["Secret.md.n62lock": stamp]], device: "mac-1")
        #expect(storage.rewriteProgress().keys.sorted() == [records[0].id])
    }

    @Test func theSynchronizerKeepsTheProgressWhenItAcknowledges() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        let url = root.appendingPathComponent(LockJournalAcks.path(device: "mac-1"))
        let updated = try LockJournalAcks.updated(
            try Data(contentsOf: url), device: "mac-1", adding: [records[0].id], records: [records[0].id])
        try updated.write(to: url)
        #expect(storage.rewriteProgress()[records[0].id]?["Secret.md.n62lock"] == [stamp])
        #expect(storage.acknowledged(by: "mac-1") == [records[0].id])
    }

    @Test func carriedProgressVouchesForTheNewFileAndStillForTheOldOne() throws {
        let fixture = try storage(with: 2)
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Secret.md.n62lock"
        // The first record was applied by this device, the second by another one (the note went `aa` -> `bb`).
        try storage.recordRewriteProgress([records[0].id: [path: .init(before: "aa", after: "bb")]], device: "mac-1")
        try storage.recordRewriteProgress([records[1].id: [path: .init(before: "aa", after: "bb")]], device: "mac-2")

        try storage.carryRewriteProgress(from: "bb", to: "cc", device: "mac-1")
        for record in records {
            let stamps = try #require(storage.rewriteProgress()[record.id]?[path])
            #expect(stamps.contains { $0.isApplied(toNoteWithHash: "cc") }, "the note keeps the record in its new file")
            #expect(stamps.contains { $0.isApplied(toNoteWithHash: "bb") }, "a stop before the write is told")
        }
        // And once more, to the next file: still the two last ones only.
        try storage.carryRewriteProgress(from: "cc", to: "dd", device: "mac-1")
        let stamps = try #require(storage.rewriteProgress()[records[0].id]?[path])
        #expect(stamps.contains { $0.isApplied(toNoteWithHash: "dd") })
        #expect(!stamps.contains { $0.isApplied(toNoteWithHash: "bb") })
    }

    @Test func carryingLeavesAlonePendingStampsAndTakesUnchangedOnes() throws {
        let fixture = try storage(with: 2)
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Secret.md.n62lock"
        try storage.recordRewriteProgress([records[0].id: [path: .init(before: "bb", after: "zz")]], device: "mac-1")
        try storage.recordRewriteProgress([records[1].id: [path: .init(before: "bb", after: "bb")]], device: "mac-2")
        let carried = try storage.carriedRewriteProgress(from: "bb", to: "cc")
        #expect(carried[records[0].id] == nil, "bb is only the file before a write of the first record")
        #expect(carried[records[1].id] == [path: .init(before: "bb", after: "cc", alsoAfter: ["bb"])])
        try storage.carryRewriteProgress(from: "bb", to: "cc", device: "mac-1")
        #expect(storage.rewriteProgress()[records[0].id]?[path] == [.init(before: "bb", after: "zz")])
        #expect(storage.rewritesApplied(toFileWithHash: "cc") == [records[1].id], "a save keeps the looked-at record")
        #expect(storage.rewritesApplied(toFileWithHash: "dd").isEmpty, "a version the save did not write")
    }

    @Test func anAcknowledgementThatCannotBeReadIsNotWrittenOver() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(LockJournalAcks.path(device: "mac-1"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("{\"version\":1,\"device\":\"mac-1\",\"processed\":[".utf8)
        try damaged.write(to: url)

        let stamp = LockRewriteStamp(before: "aa", after: "bb")
        #expect(throws: Error.self) {
            try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        }
        #expect(throws: Error.self) { try storage.recordRewriteProgress([:], device: "mac-1") }
        #expect(throws: Error.self) { try storage.acknowledge([records[0].id], device: "mac-1") }
        #expect(try Data(contentsOf: url) == damaged, "what it holds is not replaced by a partial file")
    }

    /// The stamps of another device whose acknowledgement cannot be read are not taken for missing ones: the
    /// complete read and the carrying refuse, so a record that a note has is not replayed on it.
    @Test func theProgressOfAnAcknowledgementThatCannotBeReadIsNotTakenForNone() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        try storage.recordRewriteProgress(
            [records[0].id: ["Secret.md.n62lock": .init(before: "aa", after: "bb")]], device: "mac-1")
        #expect(storage.rewriteProgressIfComplete()?[records[0].id] != nil)
        let url = root.appendingPathComponent(LockJournalAcks.path(device: "phone"))
        try Data("{\"version\":1,".utf8).write(to: url)

        #expect(storage.rewriteProgressIfComplete() == nil)
        #expect(storage.rewriteProgress()[records[0].id] != nil, "the lenient read keeps what it can read")
        #expect(throws: Error.self) { try storage.carriedRewriteProgress(from: "bb", to: "cc") }
    }

    /// The stamp of a new file is written before the file: when the file is then not published (its path is taken
    /// by an encrypted note already), the note that stays keeps its record.
    @Test func theStampOfANewFileKeepsTheFileThatWasThere() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Secret.md.n62lock"
        try storage.recordRewriteProgress([records[0].id: [path: .init(before: "aa", after: "bb")]], device: "mac-1")
        try storage.recordRewriteProgress(
            [records[0].id: [path: .init(before: LockRewriteStamp.newFile, after: "cc")]], device: "mac-1")

        let stamps = try #require(storage.rewriteProgress()[records[0].id]?[path])
        #expect(stamps.contains { $0.isApplied(toNoteWithHash: "bb") }, "the file that stayed")
        #expect(stamps.contains { $0.isApplied(toNoteWithHash: "cc") }, "the new file")
        // A rewrite of the note names its own files only.
        try storage.recordRewriteProgress([records[0].id: [path: .init(before: "cc", after: "dd")]], device: "mac-1")
        #expect(storage.rewriteProgress()[records[0].id]?[path] == [.init(before: "cc", after: "dd")])
    }

    @Test func aStampWithOlderFilesIsStoredAndRead() throws {
        let fixture = try storage()
        let (storage, records, root) = (fixture.storage, fixture.records, fixture.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = LockRewriteStamp(before: "aa", after: "cc", alsoAfter: ["bb"])
        try storage.recordRewriteProgress([records[0].id: ["Secret.md.n62lock": stamp]], device: "mac-1")
        #expect(storage.rewriteProgress()[records[0].id]?["Secret.md.n62lock"] == [stamp])
    }
}
