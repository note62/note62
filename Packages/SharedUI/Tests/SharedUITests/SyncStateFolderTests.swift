import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Two folders of one vault ID on one device: the sync state decides about deletions only for the folder it describes.
/// For the other one the run joins both sides and deletes nothing.
@MainActor
@Suite struct SyncStateFolderTests {
    typealias Device = VaultIDAdoptionFirstDownloadTests.Device

    /// Opens `folder`, synchronizes it and closes it again.
    private func synchronize(_ folder: TempFolder, on device: Device) async throws {
        let model = device.model()
        await model.open(folder: folder.url)
        let sync = try #require(model.session?.sync)
        #expect(await eventually { sync.started })
        await sync.syncNow()
        #expect(sync.failure == nil && sync.failedFiles.isEmpty)
        model.shutdown()
    }

    @Test func anotherFolderWithTheSameIDDeletesNothing() async throws {
        let device = try await Device()
        let shared = try await device.connect(device.known, firstDownload: false)
        try await synchronize(device.known, on: device)
        #expect(device.known.exists("Two.md"))

        // The second folder has the ID of the first one and only a part of its files.
        try FileManager.default.removeItem(at: device.folder.url)
        try FileManager.default.copyItem(at: device.known.url, to: device.folder.url)
        try FileManager.default.removeItem(at: device.folder.url.appendingPathComponent("Two.md"))
        try Data("Four".utf8).write(to: device.folder.url.appendingPathComponent("Four.md"))
        #expect(try Vault.open(at: device.folder.url).id == shared)
        try await synchronize(device.folder, on: device)
        #expect(await device.server.text("Two.md") == "Two")
        #expect(device.folder.exists("Two.md"))
        #expect(await device.server.text("Four.md") == "Four")

        // The first folder again: it never had the file that came from the second one.
        try await synchronize(device.known, on: device)
        for name in ["One", "Two", "Three", "Four"] {
            #expect(await device.server.text("\(name).md") == name)
            #expect(device.known.exists("\(name).md"))
        }

        // In the folder the state describes a deletion is a deletion, as always.
        try FileManager.default.removeItem(at: device.known.url.appendingPathComponent("One.md"))
        try await synchronize(device.known, on: device)
        #expect(await device.server.text("One.md") == nil)
    }
}
