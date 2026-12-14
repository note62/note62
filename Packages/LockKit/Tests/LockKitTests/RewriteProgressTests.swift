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
}
