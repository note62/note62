import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct JournalTests {
    private let day: TimeInterval = 24 * 3600
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(
        _ direction: LockJournalRecord.Direction = .lock, device: String = "mac-1", at date: Date? = nil,
        from: String = "Note.md"
    ) throws -> LockJournalRecord {
        let locked = from + ".n62lock"
        let item = direction == .lock ? LockJournalRecord.Item(from: from, to: locked) : .init(from: locked, to: from)
        return try .transition(direction, items: [item], device: device, time: date ?? base)
    }

    @Test func recordRoundTripsAndNeverCarriesContent() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let first = try LockJournalRecord.transition(
            .lock,
            items: [
                .init(from: "Note.md", to: "Note.md.n62lock"),
                .init(
                    from: "attachments/a.jpg", to: "attachments/a.jpg.n62lock", mode: .inPlace, isAttachment: true),
                .init(from: "attachments/b.jpg", to: "attachments/b-2.jpg.n62lock", mode: .copy, isAttachment: true),
            ], device: "mac-1", time: base)
        let url = try storage.append(first)
        #expect(url.lastPathComponent == "20270115T080000Z-mac-1-\(first.id).json")
        #expect(storage.records() == [first])
        // Only paths, direction, time and device are written.
        let json = text(try Data(contentsOf: url))
        for key in ["\"direction\"", "\"items\"", "\"from\"", "\"to\"", "\"mode\"", "\"device\"", "\"time\""] {
            #expect(json.contains(key))
        }
        #expect(!json.contains("hash"))
        let rewrite = try LockJournalRecord.rewrite([.init(from: "a/X.md", to: "b/X.md")], device: "mac-1", time: base)
        try storage.append(rewrite)
        #expect(Set(storage.records().map(\.id)) == [first.id, rewrite.id])
    }

    @Test func aCancellationNamesTheRecordAndItemsItWithdrawsAndADiscardedRecordIsGone() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let transition = try record()
        try storage.append(transition)
        let cancel = try LockJournalRecord.cancel(transition.items, of: transition.id, device: "mac-1", time: base)
        try storage.append(cancel)
        let read = storage.records().first { $0.kind == .cancel }
        #expect(read == cancel)
        #expect(read?.cancels == transition.id)
        // A cancellation without a valid target, or with a direction, is not a record.
        expectLockError(try LockJournalRecord(kind: .cancel, time: base, device: "mac-1", items: transition.items))
        expectLockError(
            try LockJournalRecord(
                kind: .cancel, time: base, device: "mac-1", direction: .lock, items: transition.items,
                cancels: transition.id))
        expectLockError(try LockJournalRecord.cancel(transition.items, of: "not-a-uuid", device: "mac-1"))
        storage.discard(transition)
        #expect(storage.records() == [cancel])
    }

    @Test func aRecordIsNeverReplaced() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let first = try record()
        let url = try storage.append(first)
        let before = try Data(contentsOf: url)
        expectLockError(try storage.append(first))
        #expect(try Data(contentsOf: url) == before)
        // No temporary file is left behind.
        let names = try FileManager.default.contentsOfDirectory(atPath: storage.directory.path)
        #expect(names == [url.lastPathComponent])
    }

    @Test func twoDevicesWriteDifferentFiles() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let one = try record(device: "mac-1")
        let two = try record(device: "iphone-2")
        #expect(try storage.append(one) != storage.append(two))
        #expect(storage.records().count == 2)
    }

    @Test func damagedForeignAndMisnamedFilesAreSkipped() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let good = try record()
        let goodURL = try storage.append(good)
        let directory = storage.directory
        try Data("not json".utf8).write(to: directory.appendingPathComponent("20270115T080000Z-x-bad.json"))
        try Data([0xFF, 0xFE, 0x00]).write(to: directory.appendingPathComponent("20270115T080000Z-y-bad2.json"))
        // A valid record under the wrong name.
        try FileManager.default.copyItem(at: goodURL, to: directory.appendingPathComponent("renamed.json"))
        try Data("{}".utf8).write(to: directory.appendingPathComponent(".hidden.json"))
        #expect(storage.records() == [good])
    }

    @Test func invalidRecordsAreRejected() throws {
        let item = LockJournalRecord.Item(from: "a.md", to: "a.md.n62lock")
        expectLockError(try LockJournalRecord.transition(.lock, items: [], device: "d"))
        expectLockError(try LockJournalRecord.transition(.lock, items: [item], device: "bad device"))
        expectLockError(try LockJournalRecord.transition(.lock, items: [.init(from: "../a.md", to: "b")], device: "d"))
        expectLockError(try LockJournalRecord.transition(.lock, items: [.init(from: "/a.md", to: "b")], device: "d"))
        expectLockError(
            try LockJournalRecord.transition(.lock, items: [.init(from: ".note62/x", to: "b")], device: "d"))
        expectLockError(try LockJournalRecord.transition(.lock, items: [.init(from: "a", to: "a")], device: "d"))
        expectLockError(try LockJournalRecord.rewrite([], device: "d"))
        expectLockError(try LockJournalRecord(id: "NOT-A-UUID", kind: .rewrite, time: base, device: "d"))
        // A hostile file with an unknown version or a path outside the vault does not decode.
        let id = UUID().uuidString.lowercased()
        let hostile = Data(
            (#"{"version":2,"id":"\#(id)","kind":"rewrite","time":"2027-01-15T08:00:00Z","device":"d","#
                + #""rewrites":[{"from":"a","to":"b"}]}"#).utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(throws: (any Error).self) { try decoder.decode(LockJournalRecord.self, from: hostile) }
    }

    @Test func aRewriteIsRemovedOnlyAfterItsAuthorReplayedItToo() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let rewrite = try LockJournalRecord.rewrite(
            [.init(from: "a/X.md", to: "b/X.md")], device: "mac-1", time: base)
        try storage.append(rewrite)
        try storage.acknowledge([], device: "iphone-2")
        let now = base.addingTimeInterval(100 * day)

        // The other device has not replayed it, and the author has not either: the locked notes of both wait for it.
        #expect(try storage.prune(now: now) == 0)
        try storage.acknowledge([rewrite.id], device: "iphone-2")
        #expect(try storage.prune(now: now) == 0, "the author wrote it, but its own locked notes were not rewritten")
        try storage.acknowledge([rewrite.id], device: "mac-1")
        #expect(try storage.prune(now: now) == 1)
    }

    @Test func recordsAreRemovedOnlyAfterEveryKnownDeviceProcessedThem() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let old = try record(device: "mac-1", at: base)
        let recent = try record(device: "mac-1", at: base.addingTimeInterval(80 * day), from: "Other.md")
        try storage.append(old)
        try storage.append(recent)
        // A second device exists (it acknowledged something else), so the old record is not enough "seen".
        let other = try record(device: "iphone-2", at: base.addingTimeInterval(80 * day), from: "Third.md")
        try storage.append(other)
        let now = base.addingTimeInterval(100 * day)

        #expect(try storage.prune(now: now) == 0)
        try storage.acknowledge([old.id], device: "iphone-2")
        #expect(storage.acknowledged(by: "iphone-2") == [old.id])
        #expect(try storage.prune(now: now) == 1)
        #expect(Set(storage.records().map(\.id)) == [recent.id, other.id])
        // Younger than 90 days stays even when everybody saw it.
        try storage.acknowledge([recent.id, other.id], device: "iphone-2")
        try storage.acknowledge([recent.id, other.id], device: "mac-1")
        #expect(try storage.prune(now: now) == 0)
        #expect(try storage.prune(now: base.addingTimeInterval(200 * day)) == 2)
        #expect(storage.records().isEmpty)
        // The acknowledgements forget removed records.
        try storage.acknowledge([], device: "mac-1")
        #expect(storage.acknowledged(by: "mac-1").isEmpty)
    }

    @Test func acknowledgementsCannotEscapeTheFolder() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        expectLockError(try storage.acknowledge([], device: "../evil"))
        #expect(storage.acknowledged(by: "../evil").isEmpty)
    }

    @Test func pendingTransitionsSurviveUntilFinished() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let one = try record(from: "One.md")
        let two = try record(from: "Two.md")
        try storage.beginPending(one, existingTargets: ["One.md.n62lock"])
        try storage.beginPending(two)
        #expect(Set(storage.pending().map(\.record.id)) == [one.id, two.id])
        #expect(storage.pending().first { $0.record.id == one.id }?.existingTargets == ["One.md.n62lock"])
        storage.finishPending(id: one.id)
        #expect(storage.pending().map(\.record) == [two])
        storage.finishPending(id: "../../x")
        storage.finishPending(id: two.id)
        #expect(storage.pending().isEmpty)
        // The marker is not part of the synchronized journal.
        #expect(storage.records().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: storage.directory.path))
    }

    @Test func attachmentNames() {
        #expect(LockedAttachment.isProtected("photo.jpg.n62lock"))
        #expect(LockedAttachment.isProtected("PHOTO.JPG.N62LOCK"))
        #expect(!LockedAttachment.isProtected("Note.md.n62lock"))
        #expect(!LockedAttachment.isProtected(".n62lock"))
        #expect(!LockedAttachment.isProtected("photo.jpg"))
        #expect(LockedAttachment.plainName(of: "photo.jpg.n62lock") == "photo.jpg")
        #expect(LockedAttachment.plainName(of: "photo.jpg") == nil)
        #expect(LockedAttachment.protectedName(for: "photo.jpg") == "photo.jpg.n62lock")
        #expect(LockedAttachment.plainPath(of: "a/attachments/photo.jpg.n62lock") == "a/attachments/photo.jpg")
        #expect(LockedAttachment.plainPath(of: "a/Note.md.n62lock") == nil)
    }

    @Test func aTransitionThatIsNotWhatTheAppWritesIsNotARecord() throws {
        // In place means `X` becomes `X.n62lock` (and back): a record that names an unrelated target is refused.
        func transition(_ direction: LockJournalRecord.Direction, _ from: String, _ to: String) throws {
            _ = try LockJournalRecord.transition(direction, items: [.init(from: from, to: to)], device: "d")
        }
        expectLockError(try transition(.lock, "Keep.md", "Other.md"))
        expectLockError(try transition(.lock, "Keep.md", "Other.md.n62lock"))
        expectLockError(try transition(.unlock, "Keep.md.n62lock", "Other.md"))
        // A copy names its own target.
        _ = try LockJournalRecord.transition(
            .lock, items: [.init(from: "a.jpg", to: "a-2.jpg.n62lock", mode: .copy, isAttachment: true)], device: "d")
    }

    @Test func aDeviceThatNeverAcknowledgedKeepsRecordsUntilTheHardLimit() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockJournalStorage(vaultRoot: root)
        let old = try record(device: "mac-1", at: base)
        try storage.append(old)
        // A silent device registered itself with an empty acknowledgement.
        try storage.acknowledge([], device: "iphone-2")
        #expect(storage.knownDevices() == ["mac-1", "iphone-2"])
        #expect(try storage.prune(now: base.addingTimeInterval(200 * day)) == 0)
        // It may have disappeared for good: after the hard limit the record goes anyway.
        #expect(try storage.prune(now: base.addingTimeInterval(400 * day)) == 1)
        #expect(storage.records().isEmpty)
    }

    @Test func theAcknowledgementOfADeviceIsReadFromItsBytes() throws {
        let data = try LockJournalAcks.updated(nil, device: "mac-1", adding: ["a"], records: ["a", "b"])
        #expect(LockJournalAcks.processed(in: data, device: "mac-1") == ["a"])
        #expect(LockJournalAcks.processed(in: data, device: "iphone-2").isEmpty)
        #expect(LockJournalAcks.processed(in: Data("junk".utf8), device: "mac-1").isEmpty)
        let empty = try LockJournalAcks.updated(nil, device: "mac-1", adding: [], records: [])
        #expect(LockJournalAcks.processed(in: empty, device: "mac-1").isEmpty)
    }
}

@Suite struct LockFileStampTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aStampChangesWhenTheContentGrows() throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a")
        try Data("one".utf8).write(to: file)
        let before = try #require(LockFileStamp.of(file))
        #expect(LockFileStamp.of(file) == before)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
        #expect(LockFileStamp.of(file) != before)
    }

    @Test func aMissingFileOrAFolderHasNoStamp() throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LockFileStamp.of(dir) == nil)
        #expect(LockFileStamp.of(dir.appendingPathComponent("missing")) == nil)
    }

    @Test func aRecordedStampSurvivesTheMark() throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = LockJournalStorage(vaultRoot: dir)
        let record = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "a.n62lock", to: "a", isAttachment: true)], device: "d")
        try journal.beginPending(record)
        let file = dir.appendingPathComponent("a")
        try Data("x".utf8).write(to: file)
        journal.recordPublished(id: record.id, path: "a", file: file)
        let mark = try #require(journal.pending().first)
        #expect(mark.published?["a"] == LockFileStamp.of(file))
    }
}
