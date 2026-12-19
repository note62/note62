import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// The grouping of the views of tasks by folder, area and project (docs/07, "Oblasti, projekty a seskupení").
@MainActor
@Suite struct TaskAreaViewTests {
    private func titles(_ model: TaskViewModel) -> [String] {
        model.sections.map { section in
            switch section.bucket?.key {
            case .area(let name)?, .folder(let name)?, .project(let name)?: name
            case .unassigned?: "-"
            case nil: "?"
            }
        }
    }

    private func loaded(
        _ model: TaskViewModel, until condition: () -> Bool
    ) async -> Bool {
        for _ in 0..<200 {
            await model.reload()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func byAreaGroupsByRoleFolderAndTaskAreaWithNoAreaLast() async throws {
        let folder = try TempFolder()
        try folder.write("Areas/Work/a.md", "- [ ] work\n")
        try folder.write("Areas/Health/b.md", "- [ ] health\n")
        try folder.write("Projects/Site/c.md", "- [ ] site\n")
        try folder.write("Inbox/d.md", "---\ntask_area: Health\n---\n- [ ] vitamins\n")
        try folder.write("Inbox/e.md", "---\ntask_area: Family\n---\n- [ ] call\n")
        try folder.write("loose.md", "- [ ] loose\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try session.vault.applyParaTemplate(names: .english)
        let model = TaskViewModel(session: session, kind: .byArea)
        model.grouping = .area
        let done = await loaded(model) { model.count == 6 }
        #expect(done)
        // Areas by name, then the group without an area (its project below it); a task area without a folder is kept.
        #expect(titles(model) == ["Family", "Health", "Work", "-", "Site"])
        let health = try #require(model.sections.first { $0.bucket?.key == .area("Health") })
        #expect(Set(health.rows.map(\.task.text)) == ["health", "vitamins"])
        let family = try #require(model.sections.first { $0.bucket?.key == .area("Family") })
        #expect(family.bucket?.hasFolder == false)
        #expect(model.sections.last?.bucket?.parent == .unassigned)
    }

    @Test func groupingByFolderNeedsNoRoles() async throws {
        let folder = try TempFolder()
        try folder.write("A/a.md", "- [ ] one\n")
        try folder.write("B/b.md", "- [ ] two\n")
        try folder.write("root.md", "- [ ] three\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .noDate)
        model.grouping = .topLevelFolder
        let done = await loaded(model) { model.count == 3 }
        #expect(done)
        #expect(titles(model) == ["A", "B", "-"])
        model.grouping = nil
        #expect(model.sections.map(\.kind) == [.all])
        #expect(model.sections.allSatisfy { $0.bucket == nil })
    }

    @Test func groupingIsRememberedPerKindOfView() {
        let scratch = TestDefaults("TaskAreaViewTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(TaskViewModel.storedGrouping(for: .byArea, defaults: defaults) == .area)
        #expect(TaskViewModel.storedGrouping(for: .today, defaults: defaults) == nil)
        TaskViewModel.storeGrouping(.project, for: .today, defaults: defaults)
        TaskViewModel.storeGrouping(nil, for: .byArea, defaults: defaults)
        #expect(TaskViewModel.storedGrouping(for: .today, defaults: defaults) == .project)
        #expect(TaskViewModel.storedGrouping(for: .byArea, defaults: defaults) == nil)
        #expect(TaskViewModel.storedGrouping(for: .upcoming, defaults: defaults) == nil)
    }
}
