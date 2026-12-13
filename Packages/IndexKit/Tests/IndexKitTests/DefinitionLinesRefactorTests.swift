import Foundation
import Testing

@testable import IndexKit

/// A definition over lines (`[ref]:` and the destination on the next line) is rewritten at its destination.
struct DefinitionLinesRefactorTests {
    @Test func renamingANoteFixesTheDestinationOnTheLineAfterTheLabel() async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "# Old\n",
            "Other.md": "See [x][ref].\n\n[ref]:\n  Old.md\n  'title'\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New.md")
        let rewrites = plan.edits.flatMap(\.rewrites)
        #expect(rewrites.count == 1)
        // The line is the one of the destination, not the one of the label.
        #expect(rewrites.first?.line == 3)
        try await fx.perform(plan)
        #expect(try fx.text("Other.md") == "See [x][ref].\n\n[ref]:\n  New.md\n  'title'\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }
}
