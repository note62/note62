import Foundation
import IndexKit
import Testing

#if canImport(Glibc)
import Glibc
#endif

@testable import MCPKit

/// One name written in the two Unicode forms (`é` as one code point or as `e` with a combining accent). A volume like
/// the ones of Linux keeps them as two files, so a tool has to look for the file that is there and must never make a
/// second one beside it. On macOS both spellings open the same file; there the tests check what is reported.
struct UnicodeForms: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The spelling on the disk.
    let folder: String
    let note: String
    /// The spelling an agent types.
    let typedFolder: String
    let typedNote: String

    var path: String { folder + "/" + note }
    var typedPath: String { typedFolder + "/" + typedNote }

    private static let composed = ("Caf\u{E9}", "R\u{E9}sum\u{E9}.md")
    private static let decomposed = ("Cafe\u{301}", "Re\u{301}sume\u{301}.md")

    static let both = [
        UnicodeForms(
            testDescription: "composed on the disk", folder: composed.0, note: composed.1,
            typedFolder: decomposed.0, typedNote: decomposed.1),
        UnicodeForms(
            testDescription: "decomposed on the disk", folder: decomposed.0, note: decomposed.1,
            typedFolder: composed.0, typedNote: composed.1),
    ]
}

/// The names in a folder with their exact code points (`==` of `String` takes both forms for the same).
private func names(in folder: URL) -> [[UInt32]] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .map { $0.unicodeScalars.map(\.value) }
}

private func scalars(_ text: String) -> [UInt32] { text.unicodeScalars.map(\.value) }

@Suite struct UnicodePathTests {
    /// A vault with one folder and one note in it, spelled exactly (POSIX calls: Foundation changes the names on macOS).
    private func makeEnv(_ forms: UnicodeForms, proposals: Bool = false) async throws -> WriteEnv {
        try await WriteEnv(
            proposals: proposals,
            prepare: { root in
                let folder = root.path + "/" + forms.folder
                try #require(mkdir(folder, 0o755) == 0)
                let file = try #require(fopen(folder + "/" + forms.note, "w"))
                fputs("# Work\n\n- [ ] Call the bank\n\nold text\n", file)
                fclose(file)
            })
    }

    /// One folder with this name, spelled as before, with exactly `count` items.
    private func expectNoTwins(_ env: WriteEnv, _ forms: UnicodeForms, count: Int = 1) {
        let folders = names(in: env.root).filter { [scalars(forms.folder), scalars(forms.typedFolder)].contains($0) }
        #expect(folders == [scalars(forms.folder)])
        #expect(names(in: env.root.appendingPathComponent(forms.folder)).count == count)
    }

    @Test(arguments: UnicodeForms.both)
    func theReadToolsFindTheNote(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let read = await env.call("read_note", ["path": .string(forms.typedPath)])
        #expect(!read.isError, "\(read.text)")
        let outline = await env.call("get_outline", ["path": .string(forms.typedPath)])
        #expect(!outline.isError, "\(outline.text)")
        let list = await env.call("list_notes", ["folder": .string(forms.typedFolder)])
        #expect(list.text.contains("sum"), "\(list.text)")
    }

    @Test(arguments: UnicodeForms.both)
    func theWriteToolsChangeTheNoteThatIsThere(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let path = JSONValue.string(forms.typedPath)
        let calls: [(String, [String: JSONValue])] = [
            ("append_to_note", ["path": path, "text": "appended"]),
            ("edit_note", ["path": path, "old_text": "old text", "new_text": "new text"]),
            ("set_properties", ["path": path, "set": ["status": "done"]]),
            ("add_tag", ["path": path, "tag": "work"]),
            ("add_task", ["path": path, "text": "Second task"]),
        ]
        for (tool, arguments) in calls {
            let result = await env.call(tool, arguments)
            #expect(!result.isError, "\(tool): \(result.text)")
        }
        expectNoTwins(env, forms)
        let text = try env.text(forms.path)
        for part in ["appended", "new text", "status: done", "work", "Second task"] {
            #expect(text.contains(part), "\(part)")
        }
    }

    @Test(arguments: UnicodeForms.both)
    func aNewNoteOfTheSameNameIsRefused(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let result = await env.call("create_note", ["path": .string(forms.typedPath), "content": "second"])
        #expect(result.isError)
        expectNoTwins(env, forms)
    }

    @Test(arguments: UnicodeForms.both)
    func aNewNoteGoesToTheFolderThatIsThere(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let created = await env.call(
            "create_note", ["path": .string(forms.typedFolder + "/New.md"), "content": "new"])
        #expect(!created.isError, "\(created.text)")
        let task = await env.call(
            "add_task", ["path": .string(forms.typedFolder + "/Tasks.md"), "text": "Water the plants"])
        #expect(!task.isError, "\(task.text)")
        expectNoTwins(env, forms, count: 3)
    }

    @Test(arguments: UnicodeForms.both)
    func aMovedNoteGoesToTheFolderThatIsThere(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        _ = await env.call("create_note", ["path": "Loose.md", "content": "loose"])
        let moved = await env.call(
            "move_note", ["from": "Loose.md", "to": .string(forms.typedFolder + "/Loose.md")])
        #expect(!moved.isError, "\(moved.text)")
        expectNoTwins(env, forms, count: 2)
        let away = await env.call("move_note", ["from": .string(forms.typedPath), "to": "Away.md"])
        #expect(!away.isError, "\(away.text)")
        #expect(env.exists("Away.md"))
        expectNoTwins(env, forms)
    }

    @Test(arguments: UnicodeForms.both)
    func aNewFolderOfTheSameNameIsNotMade(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        _ = await env.call("create_folder", ["path": .string(forms.typedFolder)])
        let inner = await env.call("create_folder", ["path": .string(forms.typedFolder + "/Inner")])
        #expect(!inner.isError, "\(inner.text)")
        expectNoTwins(env, forms, count: 2)
    }

    @Test(arguments: UnicodeForms.both)
    func aDeletedNoteComesBackToItsFolder(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let deleted = await env.call("delete_note", ["path": .string(forms.typedPath)])
        #expect(!deleted.isError, "\(deleted.text)")
        expectNoTwins(env, forms, count: 0)
        // Meanwhile another device made the folder again in the other form.
        #expect(rmdir(env.root.path + "/" + forms.folder) == 0)
        #expect(mkdir(env.root.path + "/" + forms.typedFolder, 0o755) == 0)
        let trash = await env.call("list_trash")
        let item = try #require(trash.data?["items"]?.arrayValue?.first?["path"]?.stringValue)
        let restored = await env.call("restore_from_trash", ["path": .string(item)])
        #expect(!restored.isError, "\(restored.text)")
        let folders = names(in: env.root).filter { [scalars(forms.folder), scalars(forms.typedFolder)].contains($0) }
        #expect(folders == [scalars(forms.typedFolder)])
    }

    /// The history and the audit log know the note by the name it has on the disk, whatever the agent typed.
    @Test(arguments: UnicodeForms.both)
    func theHistoryKeepsTheSpellingOfTheDisk(_ forms: UnicodeForms) async throws {
        let env = try await makeEnv(forms)
        let result = await env.call("append_to_note", ["path": .string(forms.typedPath), "text": "more"])
        #expect(!result.isError, "\(result.text)")
        let saved = try #require(env.history.versions.first)
        #expect(scalars(saved.path) == scalars(forms.path))
        let versions = await env.call("list_versions", ["path": .string(forms.typedPath)])
        #expect(!versions.isError, "\(versions.text)")
    }
}
