import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// #648: a locked note that is moved, renamed or unlocked on another device while this device still has the readable
// file. The readable file must never reach the server again ("a change wins over a deletion").
extension LockJournalSyncTests {
    private static let week: Double = 8 * 24 * 3600

    /// The locking device locks `path`, uploads, and then moves the locked file to `target`.
    private func lockAndMove(_ phone: TestDevice, _ path: String, to target: String) async throws {
        try await lock(phone, path, as: "phone")
        try await phone.sync()
        await phone.local.remove(path + ".n62lock")
        await phone.local.put(target, cipher)
        try await phone.sync()
    }

    private func expectNoReadableCopy(of secret: String) async {
        for path in await server.paths() {
            let text = await server.text(path)
            #expect(text?.contains(secret) != true, "readable content on the server at \(path)")
            #expect(path != "Secret.md" && path != "Folder/Secret.md")
        }
    }

    private func twoDevices(_ path: String) async throws -> (mac: TestDevice, phone: TestDevice) {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put(path, "readable text\n")
        try await mac.sync()
        try await phone.sync()
        return (mac, phone)
    }

    /// What the unlocking device does: the readable file replaces the encrypted one, with a record.
    private func unlock(_ phone: TestDevice, _ path: String, text: String) async throws {
        clock.advance(by: 10)
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: path + ".n62lock", to: path, mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: clock.now))
        await phone.local.put(unlocking.relativePath, try encoded(unlocking))
        await phone.local.put(path, text)
        await phone.local.remove(path + ".n62lock")
    }

    /// An attachment that moved into the folder of a journal (docs/16): its encrypted original is gone, the record names
    /// the copy in the journal. The other device does not wait for the original.
    @Test(arguments: [false, true])
    func anAttachmentThatMovedIsRemovedReadableRightAway(isEdited: Bool) async throws {
        let (mac, phone) = try await twoDevices("Pictures/pic.svg")
        let copy = "Trip/attachments/pic.svg.n62lock"
        let moving = try LockJournalRecord.transition(
            .lock,
            items: [
                .init(from: "Pictures/pic.svg", to: copy, mode: .copy, isAttachment: true),
                .init(from: "Pictures/pic.svg", to: "Pictures/pic.svg.n62lock", isAttachment: true),
            ], device: "phone", time: Date(timeIntervalSince1970: 1_800_000_000))
        await phone.local.put(moving.relativePath, try encoded(moving))
        clock.advance(by: 10)
        await phone.local.put(copy, cipher)
        await phone.local.remove("Pictures/pic.svg")
        try await phone.sync()
        if isEdited { await mac.edit("Pictures/pic.svg", "edited on the Mac\n") }

        let report = try await mac.sync()
        #expect(report.lockDeferred.isEmpty && report.lockErased == (isEdited ? [] : ["Pictures/pic.svg"]))
        #expect(await mac.local.text("Pictures/pic.svg") == nil)
        #expect(await mac.local.data(copy) == cipher)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.history.records.allSatisfy { $0.path != "Pictures/pic.svg" })
        #expect(await phone.history.records.allSatisfy { $0.path != "Pictures/pic.svg" })
        await expectNoReadableCopy(of: "edited on the Mac")

        // An older app uploads the readable file late: neither device takes it, its content is kept encrypted.
        await server.put("Pictures/pic.svg", "late upload\n")
        try await phone.sync()
        try await mac.sync()
        #expect(await phone.local.text("Pictures/pic.svg") == nil)
        #expect(await mac.local.text("Pictures/pic.svg") == nil)
        #expect(await server.data("Pictures/pic.svg") == nil)
        await expectNoReadableCopy(of: "late upload")
    }

    @Test func aMovedLockedNoteIsNotUploadedReadableWhileTheRecordIsYoung() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Archive/Secret.md.n62lock")
        await mac.edit("Secret.md", "edited on the Mac\n")

        let report = try await mac.sync()
        #expect(report.lockDeferred == ["Secret.md"])
        #expect(report.uploaded.isEmpty)
        #expect(await mac.local.text("Secret.md") == "edited on the Mac\n")
        await expectNoReadableCopy(of: "edited on the Mac")
        #expect(await server.data("Archive/Secret.md.n62lock") == cipher)
    }

    @Test func aDeviceThatDidNotSyncForLongKeepsItsEditEncryptedAfterAMove() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Archive/Secret.md.n62lock")
        await mac.edit("Secret.md", "edited on the Mac\n")
        clock.advance(by: Self.week)

        let report = try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)
        let copy = try #require(report.conflicts.first?.copyPath)
        #expect(copy.hasSuffix(".md.n62lock"))
        #expect(await mac.local.text(copy) == "ENC:" + String("edited on the Mac\n".reversed()))
        await expectNoReadableCopy(of: "edited on the Mac")
        // Run again: nothing readable appears, and the copy is an ordinary locked note that syncs.
        try await mac.sync()
        await expectNoReadableCopy(of: "edited on the Mac")
        #expect(await server.data(copy) != nil)
    }

    @Test func aRenamedLockedNoteIsTreatedLikeAMovedOne() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Renamed.md.n62lock")
        await mac.edit("Secret.md", "edited on the Mac\n")
        clock.advance(by: Self.week)

        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)
        await expectNoReadableCopy(of: "edited on the Mac")
    }

    @Test func aFolderMovedWithALockedNoteDoesNotBringTheReadableFileBack() async throws {
        let (mac, phone) = try await twoDevices("Folder/Secret.md")
        try await lock(phone, "Folder/Secret.md", as: "phone")
        try await phone.sync()
        // The whole folder moves on the phone.
        await phone.local.remove("Folder/Secret.md.n62lock")
        await phone.local.put("Moved/Folder/Secret.md.n62lock", cipher)
        try await phone.sync()
        await mac.edit("Folder/Secret.md", "edited on the Mac\n")
        clock.advance(by: Self.week)

        try await mac.sync()
        #expect(await mac.local.text("Folder/Secret.md") == nil)
        await expectNoReadableCopy(of: "edited on the Mac")
        #expect(await server.data("Moved/Folder/Secret.md.n62lock") == cipher)
    }

    @Test func anUnchangedReadableFileOfAMovedLockedNoteIsNotUploadedEither() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Archive/Secret.md.n62lock")
        clock.advance(by: Self.week)

        try await mac.sync()
        await expectNoReadableCopy(of: "readable text")
        #expect(await server.data("Archive/Secret.md.n62lock") == cipher)
    }

    @Test func aFileWithoutABaseAtTheLockedPathWaitsAndIsNotUploaded() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Archive/Secret.md.n62lock")
        // The state of this device is lost: the readable file is not known to be the one that was locked.
        await mac.storage.saveState(SyncState())
        clock.advance(by: Self.week)

        let report = try await mac.sync()
        #expect(report.uploaded.isEmpty)
        #expect(report.lockDeferred == ["Secret.md"])
        await expectNoReadableCopy(of: "readable text")
    }

    @Test func aDeletedLockedNoteIsNotBroughtBackByALocalEdit() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        await phone.local.remove("Secret.md.n62lock")
        try await phone.sync()
        await mac.edit("Secret.md", "edited on the Mac\n")
        clock.advance(by: Self.week)

        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)
        await expectNoReadableCopy(of: "edited on the Mac")
    }

    @Test func unlockingStillBringsTheReadableNoteBack() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)

        try await unlock(phone, "Secret.md", text: "back again\n")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == "back again\n")
        #expect(await server.text("Secret.md") == "back again\n")
        #expect(await server.data("Secret.md.n62lock") == nil)
    }

    @Test func unlockingAMovedNoteIsNotBlockedAndALaggingDeviceStaysSafe() async throws {
        let (mac, phone) = try await twoDevices("Secret.md")
        try await lockAndMove(phone, "Secret.md", to: "Archive/Secret.md.n62lock")
        await mac.edit("Secret.md", "edited on the Mac\n")
        // The note is unlocked at its new place before the Mac syncs.
        try await unlock(phone, "Archive/Secret.md", text: "readable at the new place\n")
        try await phone.sync()
        clock.advance(by: Self.week)

        try await mac.sync()
        // The legitimate readable version arrives, the stale edit is not uploaded at the old path.
        #expect(await mac.local.text("Archive/Secret.md") == "readable at the new place\n")
        #expect(await server.text("Archive/Secret.md") == "readable at the new place\n")
        #expect(await server.data("Secret.md") == nil)
        for path in await server.paths() { #expect(await server.text(path)?.contains("edited on the Mac") != true) }

        // Locked again at the new place: the readable file goes away, nothing readable stays on the server.
        try await lock(phone, "Archive/Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.text("Archive/Secret.md") == nil)
        #expect(await server.text("Archive/Secret.md") == nil)
        #expect(await server.data("Archive/Secret.md.n62lock") == cipher)
    }
}
