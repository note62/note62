import Foundation
import Testing

@testable import ViewsKit

@Suite struct TemplateTaskTests {
    @Test func aBoardOfTasksHasNoneFromTheTemplates() async throws {
        let env = try TestVault(copyingFixture: false)
        try env.write("Templates/Form.md", "- [ ] from the template\n")
        try env.write("Work.md", "- [ ] real\n")
        let board = try await env.engine().evaluate(
            try parseDefinition("type: kanban\nitems: tasks"))
        guard case .kanban(let kanban) = board else {
            Issue.record("not a kanban")
            return
        }
        #expect(kanban.lanes.flatMap { $0.cards.map(\.title) } == ["real"])
    }
}
