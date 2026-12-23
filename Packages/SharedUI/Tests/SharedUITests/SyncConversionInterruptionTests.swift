import Foundation
import LockKit
import SwiftUI
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private final class FakeTime: BackgroundTime {
    var refuses = false
    private(set) var begun = 0
    private(set) var ended = 0
    private var expired: (@MainActor () -> Void)?

    func begin(expired: @escaping @MainActor () -> Void) -> Int? {
        guard !refuses else { return nil }
        begun += 1
        self.expired = expired
        return begun
    }

    func end(_ task: Int) { ended += 1 }
    func expire() { expired?() }
}

/// Which request of the conversion the time runs out at.
private enum Moment: CaseIterable, Sendable {
    case beforeTheUpload
    case duringTheUpload
    case duringTheCheck
    case beforeTheSwitch
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var writes = 0
    private var reads = 0
    private var fired = false

    /// `true` once, at the first request that belongs to `moment`.
    func reaches(_ moment: Moment, _ operation: String) -> Bool {
        lock.withLock {
            if operation == "write" { writes += 1 }
            // Reading after the files were written is the check of the new place.
            if operation == "read", writes > 3 { reads += 1 }
            let now =
                switch moment {
                case .beforeTheUpload: operation == "write"
                case .duringTheUpload: writes == 4
                case .duringTheCheck: reads == 1
                // The last question to the old place, whether the written files are not in it.
                case .beforeTheSwitch: reads > 0 && operation == "stat"
                }
            guard now, !fired else { return false }
            fired = true
            return true
        }
    }
}

/// A conversion on iPhone and iPad whose time in the background runs out (issue #1160): in every phase the account,
/// the local files and the old place stay as they were.
@MainActor
@Suite struct SyncConversionInterruptionTests {
    private let newAddress = "https://example.test/new/"
    private let files = ["Plan.md": "# Plan\nthe codeword is pelican\n", "Ideas.md": "# Ideas\nmarmalade\n"]

    private struct Rig {
        let client: EncryptionClient
        let old: InMemoryRemoteServer
        let new: InMemoryRemoteServer
        let model: SyncConversionModel
        let time: FakeTime
        let awake: Awake
    }

    @MainActor private final class Awake {
        var values: [Bool] = []
    }

    private func rig() async throws -> Rig {
        let old = InMemoryRemoteServer()
        let new = InMemoryRemoteServer()
        let client = try EncryptionClient(server: old, files: files)
        client.backend.place(new, at: newAddress)
        client.service.start()
        await client.begin()
        await client.model.setEnabled(true)
        await client.service.syncNow()
        let model = SyncConversionModel(service: client.service, direction: .encrypt)
        let time = FakeTime()
        let awake = Awake()
        model.keepAlive = ConversionKeepAlive(time: time, keepAwake: { awake.values.append($0) })
        model.webDAVURL = newAddress
        model.vaultPassword = testVaultPassword
        model.vaultPasswordRepeat = testVaultPassword
        model.acknowledged = true
        await model.submit()
        return Rig(client: client, old: old, new: new, model: model, time: time, awake: awake)
    }

    private func contents(of server: InMemoryRemoteServer) async -> [String: String] {
        var found: [String: String] = [:]
        for path in await server.paths() { found[path] = await server.text(path) ?? "" }
        return found
    }

    private func localFiles(_ client: EncryptionClient) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in files.keys {
            found[path] = try String(contentsOf: client.folder.url.appendingPathComponent(path), encoding: .utf8)
        }
        return found
    }

    private func expectStayedOnTheOldPlace(_ rig: Rig, old before: [String: String]) async throws {
        #expect(rig.model.step == .form)
        #expect(rig.model.wasInterrupted && rig.model.problem == .cancelled)
        #expect(!rig.client.service.account.isEncrypted)
        #expect(rig.client.service.account.webDAVURL != newAddress)
        #expect(!(await rig.client.keyIsStored()))
        #expect(await contents(of: rig.old) == before)
        #expect(try localFiles(rig.client) == files)
    }

    @Test(arguments: Moment.allCases)
    fileprivate func theTimeRunningOutKeepsTheOldPlace(_ moment: Moment) async throws {
        let rig = try await rig()
        let before = await contents(of: rig.old)
        let requests = Requests()
        let time = rig.time
        rig.client.backend.adapterHooks.setInterleave { operation, _ in
            if requests.reaches(moment, operation) { await MainActor.run { time.expire() } }
        }

        await rig.model.confirmRecoveryKeySaved()
        rig.client.backend.adapterHooks.setInterleave(nil)

        try await expectStayedOnTheOldPlace(rig, old: before)
        #expect(rig.model.leftovers == 0)
        #expect(await rig.new.paths().isEmpty)
        #expect(rig.client.backend.interruptedConversion(vault: rig.client.vault.id) == nil)
        #expect(rig.time.begun == 1 && rig.time.ended == 1)
        #expect(rig.awake.values.last == false)
    }

    /// Without the network in the background the new place cannot be cleaned: the user is told what stays, and the
    /// next start of an app that was ended meanwhile says so too.
    @Test func whatCannotBeRemovedIsReportedAndRemembered() async throws {
        let rig = try await rig()
        let before = await contents(of: rig.old)
        let requests = Requests()
        let time = rig.time
        let hooks = rig.client.backend.adapterHooks
        hooks.setInterleave { operation, _ in
            guard requests.reaches(.duringTheUpload, operation) else { return }
            hooks.setFault { _, _ in .networkBefore }
            await MainActor.run { time.expire() }
        }

        await rig.model.confirmRecoveryKeySaved()
        hooks.setInterleave(nil)
        hooks.setFault(nil)

        try await expectStayedOnTheOldPlace(rig, old: before)
        #expect(rig.model.leftovers > 0)
        let notice = try #require(rig.client.backend.interruptedConversion(vault: rig.client.vault.id))
        #expect(notice.address == newAddress)
    }

    @Test func aConversionThatKeepsItsTimeEndsAndReleasesTheScreen() async throws {
        let rig = try await rig()
        await rig.model.confirmRecoveryKeySaved()
        guard case .done = rig.model.step else {
            Issue.record("expected done, got \(rig.model.step) \(String(describing: rig.model.problem))")
            return
        }
        #expect(!rig.model.wasInterrupted)
        #expect(rig.awake.values.first(where: { $0 }) == true && rig.awake.values.last == false)
        #expect(rig.time.begun == 1 && rig.time.ended == 1)
    }

    @Test func withoutTimeFromTheSystemLeavingTheAppStopsTheConversionAtOnce() async throws {
        let rig = try await rig()
        rig.time.refuses = true
        let before = await contents(of: rig.old)
        let requests = Requests()
        let model = rig.model
        rig.client.backend.adapterHooks.setInterleave { operation, _ in
            if requests.reaches(.duringTheUpload, operation) {
                await MainActor.run { model.appDidEnterBackground() }
            }
        }

        await rig.model.confirmRecoveryKeySaved()
        rig.client.backend.adapterHooks.setInterleave(nil)

        try await expectStayedOnTheOldPlace(rig, old: before)
        #expect(await rig.new.paths().isEmpty)
    }

    @Test func withoutTimeFromTheSystemNoConversionStartsInTheBackground() async throws {
        let rig = try await rig()
        rig.time.refuses = true
        let before = await contents(of: rig.old)
        // The app left while the conversion was being prepared, before the time was asked for.
        rig.model.appDidEnterBackground()

        await rig.model.confirmRecoveryKeySaved()

        try await expectStayedOnTheOldPlace(rig, old: before)
        #expect(await rig.new.paths().isEmpty)
        #expect(rig.awake.values.last == false)
    }
}
