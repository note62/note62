import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Identities of tasks after random edits of a note with duplicate (and recurring) tasks (docs/07).
struct IdentityPropertyTests {
    private static let templates = [
        "- [ ] Zalít květiny every week",
        "- [ ] Zalít květiny @2026-12-10 every week",
        "- [ ] Vynést bioodpad @2026-12-10 18:00 every 2 weeks !!",
        "- [ ] Jednorázový úkol",
        "- [ ] Jednorázový úkol @2026-12-14",
        "- [@] Rozpracované opakování every day",
    ]
    private static let today = TaskDate(year: 2026, month: 12, day: 12)!

    private enum Operation: CaseIterable {
        case complete, move, edit, delete, duplicate
    }

    private struct Step {
        var lines: [String]
        /// The new line of every old line (nil: the line is gone).
        var mapping: [Int: Int]
        var operation: Operation
        /// The line of the new open occurrence of a completion.
        var openLine: Int?
    }

    private static func taskLines(_ lines: [String]) -> [Int] {
        lines.indices.filter { TaskItem.parse(line: lines[$0]) != nil }
    }

    private static func step(_ lines: [String], _ random: inout SeededGenerator) -> Step? {
        let tasks = taskLines(lines)
        guard !tasks.isEmpty, let operation = Operation.allCases.randomElement(using: &random) else { return nil }
        let line = tasks.randomElement(using: &random)!
        var result = lines
        var mapping: [Int: Int] = [:]
        switch operation {
        case .complete:
            let candidates = tasks.filter {
                let task = TaskItem.parse(line: lines[$0])!
                return task.recurrence != nil && (task.state == .open || task.state == .inProgress)
            }
            guard let target = candidates.randomElement(using: &random),
                let completion = TaskItem.completeRecurring(
                    in: lines.joined(separator: "\n") + "\n", line: target, today: today)
            else { return nil }
            result = completion.text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(
                String.init)
            for old in lines.indices {
                mapping[old] = old < target ? old : old + 1
            }
            return Step(lines: result, mapping: mapping, operation: operation, openLine: completion.openLine)
        case .move:
            result.remove(at: line)
            let destination = Int.random(in: 0...result.count, using: &random)
            result.insert(lines[line], at: destination)
            for old in lines.indices {
                if old == line {
                    mapping[old] = destination
                } else {
                    var position = old > line ? old - 1 : old
                    if position >= destination { position += 1 }
                    mapping[old] = position
                }
            }
        case .edit:
            result[line] += " extra"
            for old in lines.indices { mapping[old] = old }
        case .delete:
            result.remove(at: line)
            for old in lines.indices where old != line { mapping[old] = old > line ? old - 1 : old }
        case .duplicate:
            result.insert(lines[line], at: line + 1)
            for old in lines.indices { mapping[old] = old <= line ? old : old + 1 }
        }
        return Step(lines: result, mapping: mapping, operation: operation, openLine: nil)
    }

    private func run(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        var lines: [String] = []
        for _ in 0..<Int.random(in: 2...6, using: &random) {
            lines.append(Self.templates.randomElement(using: &random)!)
            if Int.random(in: 0..<4, using: &random) == 0 { lines.append("Text mezi úkoly") }
        }
        try env.write("a.md", lines.joined(separator: "\n") + "\n")
        try await indexer.apply([.changed("a.md")])
        let note = try #require(await index.note(atPath: "a.md"))

        for number in 0..<8 {
            guard let step = Self.step(lines, &random) else { continue }
            let before = try await index.tasks(inNote: note.id)
            try env.write("a.md", step.lines.joined(separator: "\n") + "\n")
            try await indexer.apply([.changed("a.md")])
            let after = try await index.tasks(inNote: note.id)
            check(step, before: before, after: after, context: "seed \(seed), step \(number), \(step.operation)")
            lines = step.lines
        }
    }

    private func check(_ step: Step, before: [IndexedTask], after: [IndexedTask], context: String) {
        let ids = after.map(\.id)
        #expect(Set(ids).count == ids.count, "identities are unique, \(context)")
        let beforeIDs = Set(before.map(\.id))
        let key: (IndexedTask) -> String = { TaskColumns($0.task).fullKey }
        let byLine = Dictionary(uniqueKeysWithValues: after.map { ($0.line, $0) })
        let beforeCounts = Dictionary(before.map { (key($0), 1) }, uniquingKeysWith: +)

        switch step.operation {
        case .complete:
            // every old task keeps its id on the line it moved to; the completed one included
            for old in before {
                let moved = step.mapping[old.line].flatMap { byLine[$0] }
                #expect(moved?.id == old.id, "line \(old.line) keeps its id, \(context)")
            }
            if let open = step.openLine.flatMap({ byLine[$0] }) {
                #expect(!beforeIDs.contains(open.id), "the open occurrence is new, \(context)")
            }
        case .move:
            #expect(Set(ids) == beforeIDs, "moving changes no identity, \(context)")
        case .delete:
            #expect(Set(ids).isSubset(of: beforeIDs), "deleting creates no identity, \(context)")
            #expect(after.count == before.count - 1, Comment(rawValue: context))
        case .duplicate:
            #expect(beforeIDs.isSubset(of: Set(ids)), "duplicating loses no identity, \(context)")
            #expect(Set(ids).subtracting(beforeIDs).count == 1, Comment(rawValue: context))
        case .edit:
            #expect(Set(ids) == beforeIDs, "editing changes no identity, \(context)")
        }
        // a task that has no identical twin keeps its id wherever it went (not when it was deleted or completed)
        if step.operation != .complete {
            for old in before where beforeCounts[key(old)] == 1 {
                guard let new = step.mapping[old.line].flatMap({ byLine[$0] }) else { continue }
                #expect(new.id == old.id, "line \(old.line) keeps its id, \(context)")
            }
        }
    }

    @Test(arguments: Array(1...16) as [UInt64])
    func identitiesFollowTheRulesOfDocument07(seed: UInt64) async throws {
        try await run(seed: seed)
    }

    @Test(arguments: [0, 1])
    func theCompletedOneOfTwoIdenticalRecurringTasksKeepsItsId(line: Int) async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let text = "- [ ] Zalít @2026-12-10 every week\n- [ ] Zalít @2026-12-10 every week\n"
        try env.write("a.md", text)
        try await indexer.apply([.changed("a.md")])
        let note = try #require(await index.note(atPath: "a.md"))
        let ids = try await index.tasks(inNote: note.id).map(\.id)
        let completion = try #require(TaskItem.completeRecurring(in: text, line: line, today: Self.today))
        try env.write("a.md", completion.text)
        try await indexer.apply([.changed("a.md")])
        let tasks = try await index.tasks(inNote: note.id)
        let done = try #require(tasks.first { $0.line == completion.completedLine })
        let unchanged = try #require(tasks.first { $0.task.state == .open && $0.line != completion.openLine })
        let reopened = try #require(tasks.first { $0.line == completion.openLine })
        #expect(done.id == ids[line])
        #expect(unchanged.id == ids[1 - line])
        #expect(!ids.contains(reopened.id))
    }
}
