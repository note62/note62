import Foundation
import Testing

@testable import MCPKit

/// The host is told before a note is moved or deleted (so an editor can save what is typed in it first).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SettleHookTests {
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[String]] = []
        var calls: [[String]] { lock.withLock { stored } }
        func add(_ paths: [String]) { lock.withLock { stored.append(paths) } }
    }

    private static let servis = "Projects/Kolo/Servis kola.md"

    @Test func moveAndDeleteTellTheHostTheNoteFirst() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let moved = await env.call("move_note", ["from": .string(Self.servis), "to": "Projects/Kolo/Servis 2027.md"])
        #expect(!moved.isError, "\(moved.text)")
        #expect(told.calls == [[Self.servis]])
        let deleted = await env.call("delete_note", ["path": "Projects/Kolo/Servis 2027.md"])
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(told.calls == [[Self.servis], ["Projects/Kolo/Servis 2027.md"]])
    }

    @Test func movingANoteTellsTheHostAboutItsAttachmentsToo() async throws {
        let told = Told()
        let env = try await WriteEnv(
            prepare: { root in
                let folder = root.appendingPathComponent("Skici/attachments")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("Nakres.png"))
                try "# Plán\n\n![](attachments/Nakres.png)\n".write(
                    to: root.appendingPathComponent("Skici/Plán.md"), atomically: true, encoding: .utf8)
            },
            configure: { $0.settle = { told.add($0) } })
        let result = await env.call("move_note", ["from": "Skici/Plán.md", "to": "Plán.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists("attachments/Nakres.png"), "the attachment went along")
        let all = told.calls.flatMap { $0 }
        #expect(all.contains("Skici/Plán.md"))
        #expect(all.contains("Skici/attachments/Nakres.png"))
    }

    @Test func theMovePlanIsMadeAgainFromWhatTheEditorSaved() async throws {
        let diagram = "Skici/attachments/Nakres.puml"
        let env = try await WriteEnv(
            prepare: { root in
                let folder = root.appendingPathComponent("Skici/attachments")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try "@startuml\nA -> B\n@enduml\n".write(
                    to: folder.appendingPathComponent("Nakres.puml"), atomically: true, encoding: .utf8)
                try "# Plán\n\n![](attachments/Nakres.puml)\n".write(
                    to: root.appendingPathComponent("Skici/Plán.md"), atomically: true, encoding: .utf8)
            },
            configure: { configuration in
                let root = configuration.notes.vault.rootURL
                // The editor of the diagram saves an include that was typed but not saved yet.
                configuration.settle = { paths in
                    guard paths.contains(diagram) else { return }
                    try? "@startuml\n!include Jiny.puml\n@enduml\n".write(
                        to: root.appendingPathComponent(diagram), atomically: true, encoding: .utf8)
                }
            })
        let result = await env.call("move_note", ["from": "Skici/Plán.md", "to": "Plán.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists(diagram), "a diagram with an include stays where it is")
        #expect(!env.exists("attachments/Nakres.puml"))
    }

    @Test func aMoveWaitsWhenTheHostCannotSaveWhatIsTyped() async throws {
        let env = try await WriteEnv(configure: { $0.settleVault = { false } })
        let result = await env.call("move_note", ["from": .string(Self.servis), "to": "Projects/Kolo/Servis 2027.md"])
        #expect(result.isError)
        #expect(result.text.contains("cannot be saved"), "\(result.text)")
        #expect(env.exists(Self.servis))
        #expect(!env.exists("Projects/Kolo/Servis 2027.md"))
    }

    @Test func aDeleteWaitsWhenTheHostCannotSaveWhatIsTypedInAnyWindow() async throws {
        let env = try await WriteEnv(configure: { $0.settleVault = { false } })
        let note = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(note.isError && note.text.contains("cannot be saved"), "\(note.text)")
        #expect(env.exists(Self.servis))
        let unused = "attachments/Nepouzita-2026-10-01-0800.png"
        let file = await env.call("delete_file", ["path": .string(unused)])
        #expect(file.isError && file.text.contains("cannot be saved"), "\(file.text)")
        #expect(env.exists(unused))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func aMoveGoesOnWhenTheHostSavedEverything() async throws {
        let env = try await WriteEnv(configure: { $0.settleVault = { true } })
        let result = await env.call("move_note", ["from": .string(Self.servis), "to": "Projects/Kolo/Servis 2027.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists("Projects/Kolo/Servis 2027.md"))
    }

    @Test func deletingAFileTellsTheHostToo() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { $0.settle = { told.add($0) } })
        let unused = "attachments/Nepouzita-2026-10-01-0800.png"
        let result = await env.call("delete_file", ["path": .string(unused)])
        #expect(!result.isError, "\(result.text)")
        #expect(told.calls == [[unused]])
    }

    @Test func editsAndAppendsDoNotNeedIt() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let appended = await env.call("append_to_note", ["path": .string(Self.servis), "text": "Řádek"])
        #expect(!appended.isError, "\(appended.text)")
        #expect(told.calls.isEmpty)
    }

    @Test func aRefusedMoveDoesNotTouchTheHost() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let refused = await env.call("move_note", ["from": ".note62/x.md", "to": "X.md"])
        #expect(refused.isError)
        #expect(told.calls.isEmpty)
    }
}
