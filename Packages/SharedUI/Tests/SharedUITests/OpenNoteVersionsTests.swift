import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// A clock the test moves by hand.
private final class SaveTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    func date() -> Date { lock.withLock { now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { now = now.addingTimeInterval(seconds) } }
}

@MainActor
private struct Fixture {
    let folder: TempFolder
    let history: StoredVersionHistory
    let clock = SaveTestClock()
    let note: OpenNote
    let buffer = FakeBuffer()

    init(path: String = "A.md", access: ((Vault) -> OpenNote.Access)? = nil) throws {
        folder = try TempFolder()
        try folder.write(path, "# A\n")
        let clock = clock
        history = StoredVersionHistory(
            storage: InMemoryVersionHistoryStorage(), deviceName: "Test", clock: { clock.date() })
        let vault = try Vault.open(at: folder.url)
        note = OpenNote(
            vault: vault, path: path, text: try vault.readNote(at: path), autosaveDelay: .milliseconds(30),
            access: access?(vault), versions: SaveVersionRecorder(history: history))
        note.editor.attach(buffer)
    }

    /// Types and waits until the save is on disk and the version (if any) had time to arrive.
    func save(_ text: String) async {
        buffer.type(text, in: note)
        _ = await eventually { note.status == .saved }
        try? await Task.sleep(for: .milliseconds(300))
    }

    func versions(_ path: String = "A.md") async -> [HistoryVersion] {
        (try? await history.versions(of: path)) ?? []
    }
}

@MainActor
@Suite struct OpenNoteVersionsTests {
    @Test func firstSaveCreatesVersionWithoutSynchronization() async throws {
        let fixture = try Fixture()
        await fixture.save("one")
        let versions = await fixture.versions()
        #expect(versions.count == 1)
        #expect(versions.first?.reason == .saved)
        if let first = versions.first {
            let data = try await fixture.history.data(for: first)
            #expect(String(bytes: data, encoding: .utf8) == "# A\none\n")
        }
    }

    @Test func secondSaveWithinIntervalLeavesNoVersionAndALaterOneDoes() async throws {
        let fixture = try Fixture()
        await fixture.save("one")
        fixture.clock.advance(599)
        await fixture.save("two")
        #expect(await fixture.versions().count == 1)
        fixture.clock.advance(2)
        await fixture.save("three")
        #expect(await fixture.versions().count == 2)
    }

    @Test func dataFileSaveCreatesVersion() async throws {
        let fixture = try Fixture(path: "data.json")
        await fixture.save("1")
        #expect(await fixture.versions("data.json").count == 1)
    }

    @Test func lockedNoteWritesNothingReadableToHistory() async throws {
        let fixture = try Fixture(path: "S.md.n62lock") { vault in
            // Stands in for the encrypting access of a locked note: the history must not see the text anyway.
            OpenNote.Access(
                writer: { text, expected in try vault.writeNote(text, to: "S.md.n62lock", ifUnchangedFrom: expected) },
                reader: { OpenNote.DiskRead(try vault.readNote(at: "S.md.n62lock")) })
        }
        await fixture.save("secret")
        #expect(await fixture.versions("S.md.n62lock").isEmpty)
        #expect(try await fixture.history.paths().isEmpty)
    }
}
