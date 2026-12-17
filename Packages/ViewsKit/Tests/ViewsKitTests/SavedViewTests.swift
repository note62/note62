import Foundation
import Testing

@testable import ViewsKit

@Suite struct SavedViewTests {
    private let definition = ViewDefinition(
        source: ViewSource(folder: "Projects"), filters: [ViewFilter(field: "status", condition: .notEquals("done"))],
        sort: [ViewSort(column: "due")],
        layout: .table(TableLayout(columns: [ViewColumn(name: "title"), ViewColumn(name: "due", type: .date)])))

    @Test func savesAndLoadsAView() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        #expect(try store.list().isEmpty)
        try store.save(SavedView(name: "Aktivní projekty", definition: definition))
        try store.save(
            SavedView(name: "Úkoly", definition: try parseDefinition("type: calendar\nsource: folder:Tasks")))
        let loaded = try store.load(name: "Aktivní projekty")
        #expect(loaded.name == "Aktivní projekty" && loaded.formatVersion == 1)
        #expect(try loaded.parsedDefinition().get() == definition)
        let listing = try store.list()
        #expect(listing.map(\.name) == ["Aktivní projekty", "Úkoly"])
        #expect(listing.allSatisfy { if case .success = $0.view { true } else { false } })
    }

    @Test func savingTheSameViewAgainDoesNotRewriteTheFile() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "Projekty", definition: definition))
        let path = ".note62/views/Projekty.json"
        let bytes = try env.readData(path)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: env.url(path).path)
        try store.save(SavedView(name: "Projekty", definition: definition))
        #expect(try env.readData(path) == bytes)
        let attributes = try FileManager.default.attributesOfItem(atPath: env.url(path).path)
        #expect(attributes[.modificationDate] as? Date == old)
    }

    @Test func theFileLivesInTheMetadataFolderAsReadableJSON() throws {
        let env = try TestVault(copyingFixture: false)
        try SavedViewStore(vault: env.vault).save(SavedView(name: "Projekty", definition: definition))
        let text = try env.read(".note62/views/Projekty.json")
        #expect(text.hasSuffix("}\n"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(object["name"] as? String == "Projekty")
        #expect(object["formatVersion"] as? Int == 1)
        #expect((object["definition"] as? String)?.hasPrefix("type: table\nsource: folder:Projects") == true)
        #expect(text == (try env.read(".note62/views/Projekty.json")))
        // Saving the same view again writes the same bytes.
        let first = try env.readData(".note62/views/Projekty.json")
        try SavedViewStore(vault: env.vault).save(SavedView(name: "Projekty", definition: definition))
        #expect(try env.readData(".note62/views/Projekty.json") == first)
    }

    @Test func replacesAndDeletes() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "A", definition: definition))
        try store.save(SavedView(name: "A", definition: try parseDefinition("type: table\ncolumns: [title]")))
        #expect(try store.list().count == 1)
        #expect(try store.load(name: "A").definition == "type: table\ncolumns: [title]")
        try store.delete(name: "A")
        #expect(try store.list().isEmpty)
        #expect(throws: SavedViewError.notFound("A")) { try store.load(name: "A") }
        #expect(throws: SavedViewError.notFound("A")) { try store.delete(name: "A") }
    }

    @Test func refusesNamesThatAreNotFileNames() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        for name in ["", ".hidden", "a/b", "..", "a\\b", " x", "x ", "a\u{0}b", String(repeating: "x", count: 201)] {
            #expect(throws: SavedViewError.invalidName(name)) {
                try store.save(SavedView(name: name, definition: self.definition))
            }
        }
        try store.save(SavedView(name: "Žluťoučký kůň", definition: definition))
        #expect(try store.list().map(\.name) == ["Žluťoučký kůň"])
    }

    @Test func aDamagedOrNewerFileIsReportedNotThrown() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "ok", definition: definition))
        try env.write(".note62/views/broken.json", "{not json")
        try env.write(
            ".note62/views/newer.json", #"{"formatVersion": 99, "name": "newer", "definition": "type: table"}"#)
        try env.write(
            ".note62/views/bad-definition.json",
            #"{"formatVersion": 1, "name": "bad-definition", "definition": "type: gantt"}"#)
        try env.write(".note62/views/readme.txt", "ignored")
        let listing = try store.list()
        #expect(listing.map(\.name) == ["bad-definition", "broken", "newer", "ok"])
        func problem(_ name: String) -> Bool {
            guard let entry = listing.first(where: { $0.name == name }), case .failure = entry.view else {
                return false
            }
            return true
        }
        #expect(problem("broken") && problem("newer") && !problem("ok") && !problem("bad-definition"))
        let bad = try store.load(name: "bad-definition")
        guard case .failure(let error) = bad.parsedDefinition() else {
            Issue.record("expected an error")
            return
        }
        #expect(error.line == 1)
    }

    @Test func refusesASymbolicLinkedFolder() throws {
        let env = try TestVault(copyingFixture: false)
        let target = env.root.deletingLastPathComponent().appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: env.url(".note62/views"), withDestinationURL: target)
        let store = SavedViewStore(vault: env.vault)
        #expect(throws: SavedViewError.self) { try store.save(SavedView(name: "x", definition: self.definition)) }
        #expect(throws: SavedViewError.self) { _ = try store.list() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }

    @Test func savingNeverOverwritesAViewOfANewerFormat() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "Projekty", definition: definition))
        let newer = "{\"formatVersion\": 2, \"name\": \"Projekty\", \"future\": [1, 2]}\n"
        try env.write(".note62/views/Projekty.json", newer)
        #expect(throws: SavedViewError.self) { try store.save(SavedView(name: "Projekty", definition: definition)) }
        #expect(try env.read(".note62/views/Projekty.json") == newer)
        // A view of the current format is replaced as before.
        try env.write(".note62/views/Jiný.json", "{\"formatVersion\": 1}")
        try store.save(SavedView(name: "Jiný", definition: definition))
        #expect(try store.load(name: "Jiný").formatVersion == 1)
    }

    @Test func theNameInTheFileIsTheNameOfTheFile() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try env.write(".note62/views/Jedna.json", #"{"formatVersion": 1, "name": "Dvě", "definition": "type: table"}"#)
        #expect(throws: SavedViewError.nameMismatch(file: "Jedna", name: "Dvě")) { try store.load(name: "Jedna") }
    }

    @Test func aViewThatDiffersOnlyInCaseIsNotOverwritten() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "Projekty", definition: definition))
        #expect(throws: SavedViewError.nameConflict("Projekty")) {
            try store.save(SavedView(name: "projekty", definition: self.definition))
        }
        #expect(try store.list().map(\.name) == ["Projekty"])
        try store.save(SavedView(name: "Projekty", definition: definition))  // the same name is replaced
    }

    @Test func renamingKeepsTheTextOfTheDefinition() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        let text = "# comment\ntype: table\nlimit: 3"
        try store.save(SavedView(name: "A", definitionText: text))
        try store.save(SavedView(name: "B", definitionText: "type: calendar"))
        #expect(throws: SavedViewError.exists("B")) { try store.rename(from: "A", to: "B") }
        try store.rename(from: "A", to: "C")
        let loadedC = try store.load(name: "C").definition
        #expect(loadedC == text)
        let listed = try store.list().map(\.name)
        #expect(listed == ["B", "C"])
        #expect(throws: SavedViewError.notFound("A")) { try store.rename(from: "A", to: "D") }
    }

    @Test func renamingToAnotherCaseKeepsOneFileAndItsContent() throws {
        let env = try TestVault(copyingFixture: false)
        let store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "projects", definitionText: "# c\ntype: table"))
        try store.rename(from: "projects", to: "Projects")
        let files = try FileManager.default.contentsOfDirectory(atPath: env.vault.rootURL.path + "/.note62/views")
        #expect(files == ["Projects.json"])
        let content = try store.load(name: "Projects").definition
        #expect(content == "# c\ntype: table")
    }

    @Test func aFailedMoveWhileRenamingChangesNothing() throws {
        let env = try TestVault(copyingFixture: false)
        var store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "projects", definitionText: "type: table"))
        let folder = env.vault.rootURL.appendingPathComponent(".note62/views").path
        let metadata = env.vault.rootURL.appendingPathComponent(".note62").path
        // The move onto the new name fails (not by file permissions, which a superuser ignores).
        store.move = { _, _ in -1 }
        #expect(throws: (any Error).self) { try store.rename(from: "projects", to: "other") }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder)
        #expect(files == ["projects.json"])
        // No temporary file is left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: metadata).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
        let loaded = try store.load(name: "projects")
        #expect(loaded.definition == "type: table")
    }

    @Test func aFailedSecondMoveOfACaseOnlyRenameGivesTheOriginalContentBack() throws {
        let env = try TestVault(copyingFixture: false)
        var store = SavedViewStore(vault: env.vault)
        try store.save(SavedView(name: "projects", definitionText: "type: table"))
        // The first move (the new content) works; the one that changes the case fails.
        let calls = Counter()
        store.move = { from, to in
            calls.increment() == 1 ? rename(from, to) : -1
        }
        // Only a file system that ignores the case needs the second move; elsewhere there is nothing to fail.
        _ = try? store.rename(from: "projects", to: "Projects")
        let names = try store.list().map(\.name)
        #expect(names.count == 1)
        let loaded = try store.load(name: names[0])
        #expect(loaded.definition == "type: table")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
