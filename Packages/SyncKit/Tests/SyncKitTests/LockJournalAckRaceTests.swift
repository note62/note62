import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SyncKit

// Lock journal: the acknowledgement of a synchronization keeps what was written while it ran.
extension LockJournalSyncTests {
    @Test func theAcknowledgementKeepsTheProgressOfARecordWrittenDuringTheSynchronization() async throws {
        let mac = device("Mac")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        let ack = LockJournalAcks.path(device: "mac")
        #expect(await mac.local.files[ack] != nil)

        // A rename on this device finishes after the scan of the run: its record and the stamps of the pass that
        // applied it are in the vault before the acknowledgement is read.
        let id = UUID().uuidString.lowercased()
        let record = """
            {"version":1,"id":"\(id)","kind":"rewrite","time":"2027-01-15T08:00:00Z","device":"mac",\
            "rewrites":[{"from":"A.md","to":"B.md"}]}
            """
        let progress = """
            {"version":1,"device":"mac","processed":[],"rewriteProgress":{"\(id)":{"n.md.n62lock":"stamp"}}}
            """
        let injected = Injected()
        await mac.local.setBeforeOperation { store, operation in
            if operation == "scan" {
                injected.arm()
            } else if injected.fire() {
                await store.put(".note62/lock-journal/20270115T080000Z-mac-\(id).json", Data(record.utf8))
                await store.put(ack, Data(progress.utf8))
            }
        }
        try await mac.sync()
        await mac.local.setBeforeOperation(nil)

        #expect(injected.fired)
        let data = try #require(await mac.local.files[ack]?.data)
        #expect(LockJournalAcks.mentioned(in: data, device: "mac").contains(id))
    }
}

/// Fires once, at the first operation after a scan.
private final class Injected: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var done = false
    var fired: Bool { lock.withLock { done } }
    func arm() { lock.withLock { if !done { armed = true } } }
    func fire() -> Bool {
        lock.withLock {
            guard armed, !done else { return false }
            done = true
            return true
        }
    }
}
