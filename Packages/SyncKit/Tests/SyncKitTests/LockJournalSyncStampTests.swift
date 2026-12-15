import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// One request for the stamps of the encrypted copy of an edit.
private struct StampCall {
    let data: Data
    let path: String
    let ids: [String]?
    let token: Int?
    /// The newest token handed out when the stamps were asked for.
    let latest: Int
}

/// What the stamps of the encrypted copy of an edit are asked for.
private final class StampLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [StampCall] = []
    var refuses = false

    func add(_ data: Data, _ path: String, _ ids: [String]?, _ token: Int?) throws {
        try lock.withLock {
            if refuses { throw VaultError.io(path: path, message: "the stamps cannot be written") }
            calls.append(StampCall(data: data, path: path, ids: ids, token: token, latest: tokens))
        }
    }

    var all: [StampCall] { lock.withLock { calls } }

    private var tokens = 0
    /// A new token at each request: the one the stamps get tells when it was taken.
    func nextToken() -> Int {
        lock.withLock {
            tokens += 1; return tokens
        }
    }
}

extension LockJournalSyncTests {
    private func stampingDevice(_ log: StampLog) -> TestDevice {
        let kid = throwAway.kid
        let support = SyncLockSupport(
            deviceID: "mac", encrypt: { Data("ENC:".utf8) + Data($0.reversed()) }, hasKey: { $0 == kid },
            stampNewNote: { try log.add($0, $1, $2, $3) }, rewriteToken: { log.nextToken() })
        return TestDevice("Mac", server: server, clock: clock, lock: support)
    }

    private func rewrite(_ from: String, _ to: String, by writer: String) throws -> (id: String, entry: Entry) {
        let record = try LockJournalRecord.rewrite([.init(from: from, to: to)], device: writer)
        return (record.id, (record.relativePath, try encoded(record)))
    }

    /// The encrypted copy of an edit made here is a new locked note: before it is written it is stamped with the
    /// rewrite records this device had (its readable text has them), not with those that only arrive now.
    @Test func theEncryptedCopyOfAnEditIsStampedWithTheRewritesItsTextHas() async throws {
        let log = StampLog()
        let mac = stampingDevice(log)
        let phone = device("Phone")
        let known = try rewrite("A.md", "B.md", by: "mac")
        await mac.local.put(known.entry.path, known.entry.data)
        await mac.local.put("Secret.md", "See [[B]].\n")
        try await mac.sync()
        try await phone.sync()
        let arriving = try rewrite("C.md", "D.md", by: "phone")
        await phone.local.put(arriving.entry.path, arriving.entry.data)
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        await mac.edit("Secret.md", "See [[B]] again.\n")

        let report = try await mac.sync()
        let copy = try #require(report.conflicts.first?.copyPath)
        let stamps = log.all
        #expect(stamps.count == 1)
        #expect(stamps.first?.path == copy)
        #expect(stamps.first?.ids == [known.id])
        #expect(stamps.first.map { $0.token == $0.latest } == true, "the token of this run")
        let stored = await mac.local.data(copy)
        #expect(stamps.first?.data == stored)
    }

    /// When the stamps cannot be written, no copy is written and the edit stays where it is.
    @Test func anEditWhoseCopyCannotBeStampedStaysAsItIs() async throws {
        let log = StampLog()
        log.refuses = true
        let mac = stampingDevice(log)
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        await mac.edit("Secret.md", "edited on the Mac\n")

        let report = try await mac.sync()
        #expect(report.conflicts.isEmpty)
        #expect(await mac.local.text("Secret.md") == "edited on the Mac\n")
        #expect(await mac.local.files.keys.allSatisfy { !$0.contains("conflict") })
    }
}
