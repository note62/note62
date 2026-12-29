import AgentKit
import Foundation
import Observation
import Testing
import VaultKit

@testable import EditorKit
@testable import SharedUI

/// What the chips of the composer attach when the context changed between two polls of the panel.
extension AgentPanelModelTests {
    @Test func aNoteOpenedAgainIsAttachedEvenWhenNobodyPolledTheContextInBetween() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\n", "Other.md": "# Other\n"])
        defer { finish(setup) }
        let first = NSObject()
        let second = NSObject()
        let third = NSObject()
        var source = AgentComposerContext(note: "Garden.md", noteToken: ObjectIdentifier(first))
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        panel.refreshContext()
        panel.dismissNoteChip()
        #expect(panel.attachedContext.currentNote == nil)

        // The panel was not on screen (no polling): another note was shown and the first one was opened again.
        source = AgentComposerContext(note: "Other.md", noteToken: ObjectIdentifier(second))
        source = AgentComposerContext(note: "Garden.md", noteToken: ObjectIdentifier(third))
        #expect(panel.attachedContext.currentNote == "Garden.md")
    }

    @Test func aSelectionMadeSinceTheLastPollCanBeTakenOff() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\n"])
        defer { finish(setup) }
        var source = AgentComposerContext(
            note: "Garden.md", selection: AgentContext.Selection(path: "Garden.md", text: "Garden"))
        let panel = AgentPanelModel(
            vault: setup.session.vault, settings: setup.settings, indexProvider: { setup.session.index },
            context: { source })
        panel.refreshContext()

        // The selection changed and nobody polled the context yet: the chip shows the new one, so that is the one
        // its remove button takes off.
        source.selection = AgentContext.Selection(path: "Garden.md", text: "Garden Beds")
        #expect(panel.attachedContext.selection?.text == "Garden Beds")
        panel.dismissSelectionChip()
        #expect(panel.attachedContext.selection == nil)
        panel.refreshContext()
        #expect(panel.attachedContext.selection == nil)
    }

    /// The chips follow the selection by observation; a move of the caret alone wakes nobody (#1454).
    @Test func theContextFollowsTheSelectionButNotTheCaret() async throws {
        let setup = try await setup([], files: ["Garden.md": "# Garden\nBeds\n"])
        defer { finish(setup) }
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote != nil })
        let note = try #require(setup.session.openNote)
        let panel = AgentPanelModel(session: setup.session, settings: setup.settings)
        panel.refreshContext()
        panel.dismissNoteChip()

        func changes(by action: () -> Void) -> Bool {
            nonisolated(unsafe) var changed = false
            withObservationTracking {
                _ = panel.currentContext
            } onChange: {
                changed = true
            }
            action()
            return changed
        }
        #expect(!changes { note.editor.selection = NSRange(location: 3, length: 0) })
        #expect(note.cursor.selection.location == 3)
        // The text of the editor starts with the hidden ID of the note.
        let word = (note.text as NSString).range(of: "Garden")
        #expect(changes { note.editor.selection = word })
        #expect(panel.currentContext.selection?.text == "Garden")
        panel.refreshContext()
        #expect(panel.context.selection?.text == "Garden")
        #expect(changes { note.editor.selection = NSRange(location: 0, length: 0) })
        #expect(panel.currentContext.selection == nil)
    }
}
