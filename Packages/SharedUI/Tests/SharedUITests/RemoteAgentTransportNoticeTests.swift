import Foundation
import Testing

@testable import SharedUI

/// Which remote agents run on the server of the encrypted synchronization (their connection is encrypted).
struct RemoteAgentTransportNoticeTests {
    private func account(url: String, encrypted: Bool = true, kind: SyncAdapterKind = .webDAV) -> SyncAccount {
        SyncAccount(kind: kind, webDAVURL: url, isEncrypted: encrypted)
    }

    @Test func theSameHostWithAnEncryptedAccountWarns() {
        let encrypted = account(url: "https://notes.example.test/dav/")
        #expect(
            RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://notes.example.test/v/main/.note62d/acp", account: encrypted))
        // The case of the host name and the port do not make another server.
        #expect(
            RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://Notes.Example.test:8443/acp", account: encrypted))
    }

    @Test func anotherHostOrAnAccountWithoutEncryptionDoesNotWarn() {
        let encrypted = account(url: "https://notes.example.test/dav/")
        #expect(
            !RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://agents.example.test/acp", account: encrypted))
        #expect(
            !RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://notes.example.test.evil.test/acp", account: encrypted))
        let plain = account(url: "https://notes.example.test/dav/", encrypted: false)
        #expect(
            !RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://notes.example.test/acp", account: plain))
        let storage = account(url: "", kind: .s3)
        #expect(
            !RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                address: "wss://notes.example.test/acp", account: storage))
        #expect(!RemoteAgentTransportNotice.sharesEncryptedSyncServer(address: "", account: encrypted))
        #expect(!RemoteAgentTransportNotice.sharesEncryptedSyncServer(address: "not an address", account: encrypted))
    }

    @Test func theTextsSayWhatProtectsTheConnection() {
        #expect(RemoteAgentTransportNotice.general.contains("TLS"))
        #expect(RemoteAgentTransportNotice.encrypted.contains("encrypted"))
    }
}
