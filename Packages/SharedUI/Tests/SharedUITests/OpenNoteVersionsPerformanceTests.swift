import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// Saving in a vault the size of a real one (thousands of notes, a history with tens of thousands of versions, a note of
/// megabytes) is not slowed down by the version that is kept: the history is written off the main thread, after the file.
@MainActor
@Suite struct OpenNoteVersionsPerformanceTests {
    private func makeVault(notes: Int) throws -> TempFolder {
        let folder = try TempFolder()
        let body = String(repeating: "Line of an ordinary note with some words in it.\n", count: 20)
        for number in 0..<notes {
            try folder.write("folder\(number % 50)/note\(number).md", "# Note \(number)\n\(body)")
        }
        let line = "A line of a long note, about sixty characters or so.\n"
        try folder.write("Big.md", String(repeating: line, count: 40_000))
        return folder
    }

    /// The time until the editor reports the note as saved, for one typed character.
    private func timeOfSave(_ note: OpenNote, _ buffer: FakeBuffer, _ text: String) async -> Double {
        let started = Date()
        buffer.type(text, in: note)
        _ = await eventually { note.status == .saved }
        return Date().timeIntervalSince(started)
    }

    @Test func savingWithAHugeHistoryIsNotSlower() async throws {
        let notes = 3_000
        let folder = try makeVault(notes: notes)
        let historyFolder = try TempFolder()
        let storage = FileVersionHistoryStorage(directory: historyFolder.url)
        let now = Date().timeIntervalSince1970
        let versions = (0..<(notes * 5)).map { number in
            HistoryVersion(
                id: "v\(number)", path: "folder\(number % 50)/note\(number % notes).md",
                hash: "hash\(number)", size: 1_000, date: now - Double(number % 3_000), reason: .saved,
                device: "Test")
        }
        try await storage.saveIndex(HistoryIndex(versions: versions))
        let history = StoredVersionHistory(storage: storage, deviceName: "Test")

        let vault = try Vault.open(at: folder.url)
        var results: [(String, Double)] = []
        for (label, recorder) in [("with", SaveVersionRecorder(history: history)), ("without", nil)] {
            let note = OpenNote(
                vault: vault, path: "Big.md", text: try vault.readNote(at: "Big.md"),
                autosaveDelay: .milliseconds(20), versions: recorder)
            let buffer = FakeBuffer()
            note.editor.attach(buffer)
            var times: [Double] = []
            for step in 0..<5 { times.append(await timeOfSave(note, buffer, "x\(step)")) }
            results.append((label, times.sorted()[times.count / 2]))
            note.close()
        }
        let recorded = Date()
        let kept = try await history.recordSave(path: "folder1/note1.md", data: Data("fresh text\n".utf8))
        let recordTime = Date().timeIntervalSince(recorded)
        print("PERF notes=\(notes) versions=\(versions.count) bigNote=2MB")
        print("PERF median save (ms): with=\(Int(results[0].1 * 1000)) without=\(Int(results[1].1 * 1000))")
        print("PERF recordSave in the background (ms): \(Int(recordTime * 1000)), kept=\(kept != nil)")
        #expect(results[0].1 < results[1].1 * 2 + 1)
        #expect(recordTime < 5)
    }
}
