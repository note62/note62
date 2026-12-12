import Foundation
import TasksKit
import Testing

@testable import SharedUI
@testable import VaultKit

/// What the buttons of a notification write (issue 224): the line of the task and nothing else, and never over a
/// change that nobody has seen.
@MainActor
@Suite struct TaskNotificationWriteTests {
    private func response(
        _ harness: Harness, _ action: TaskNotificationResponse.Kind, text: String, path: String = "A.md"
    ) async throws -> TaskNotificationResponse {
        let notes = try #require(await harness.session.index?.notes())
        let tasks =
            try await harness.session.index?.tasks(inNote: try #require(notes.first { $0.path == path }).id) ?? []
        let task = try #require(tasks.first { $0.task.text == text })
        return TaskNotificationResponse(
            kind: action, vaultID: harness.session.vault.id, taskID: task.id, notePath: path, line: task.line,
            source: task.task.source)
    }

    /// The BOM and the line endings are the other editor's: every button changes the line of the task and nothing else.
    @Test(arguments: [TaskReminderAction.done, .snooze, .tomorrow])
    func everyButtonKeepsTheBOMAndTheLineEndingsOfTheNote(_ action: TaskReminderAction) async throws {
        let before = Data("\u{FEFF}# Note\r\n- [ ] call @2026-12-11 08:30\r\nlast line, no newline".utf8)
        let harness = try await Harness([:], bytes: ["A.md": before])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(action), text: "call")
        await harness.service.perform(reply, in: harness.session)
        #expect(harness.service.lastActionFailure == nil)
        let after = try harness.folder.read("A.md")
        let prefix = Data("\u{FEFF}# Note\r\n- [".utf8)
        let suffix = Data("\r\nlast line, no newline".utf8)
        #expect(after.starts(with: prefix))
        #expect(after.suffix(suffix.count) == suffix)
        #expect(after != before)
    }

    /// A change that lands between the read and the replacement is not overwritten: the action reads again.
    @Test func aChangeBetweenTheReadAndTheWriteIsKeptAndTheActionStillHappens() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        let path = harness.folder.url.appendingPathComponent("A.md").path
        let prefix = harness.session.vault.rootURL.path
        let once = Flag()
        AtomicFile.replaceHook.set(
            prefix: prefix,
            afterCheck: {
                guard !once.isSet else { return }
                once.set()
                try? Data("- [ ] call @2026-12-11 14:30\nwritten by somebody else\n".utf8)
                    .write(to: URL(fileURLWithPath: path))
            })
        defer { AtomicFile.replaceHook.clear(prefix: prefix) }
        await harness.service.perform(reply, in: harness.session)
        #expect(
            try harness.read("A.md")
                == "- [x] call @2026-12-11 14:30 done:2026-12-11\nwritten by somebody else\n")
        #expect(harness.service.lastActionFailure == nil)
    }

    /// A note that never stops changing is reported, and what the other program wrote is still there.
    @Test func aNoteThatKeepsChangingIsNotOverwrittenAndTheFailureIsShown() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        let reply = try await response(harness, .action(.done), text: "call")
        let path = harness.folder.url.appendingPathComponent("A.md").path
        let prefix = harness.session.vault.rootURL.path
        let counter = Counter()
        AtomicFile.replaceHook.set(
            prefix: prefix,
            afterCheck: {
                let number = counter.next()
                try? Data("- [ ] call @2026-12-11 14:30\nedit \(number)\n".utf8).write(to: URL(fileURLWithPath: path))
            })
        defer { AtomicFile.replaceHook.clear(prefix: prefix) }
        await harness.service.perform(reply, in: harness.session)
        #expect(harness.service.lastActionFailure != nil)
        #expect(try harness.read("A.md").hasPrefix("- [ ] call @2026-12-11 14:30\nedit "))
    }
}

/// A number that counts up, from any thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
