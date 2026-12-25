#if canImport(AppKit) || canImport(UIKit)
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What the editor offers at the caret, the same for the Mac and iOS.
@MainActor @Suite struct TypingCompletionTests {
    private struct Editor {
        let core: EditorCore
        let buffer: StringBuffer
        let storage: NSTextStorage
    }

    private final class StringBuffer: EditorBuffer {
        var text: String
        init(_ text: String) { self.text = text }
        func replace(_ range: NSRange, with replacement: String) {}
        func load(_ text: String) { self.text = text }
        func reveal(_ range: NSRange) {}
        func linksDidChange() {}
    }

    private func editor(_ text: String, configuration: EditorConfiguration = EditorConfiguration()) -> Editor {
        let session = EditorSession(text: text, clock: ManualClock())
        session.tagProvider = { [EditorTag(name: "work", count: 2)] }
        session.suggestionProvider = { _ in [LinkSuggestion(kind: .note, title: "Plan")] }
        let storage = NSTextStorage()
        let core = EditorCore(storage: storage, session: session, configuration: configuration, appearance: .light)
        core.highlight.load(text)
        let buffer = StringBuffer(text)
        session.attach(buffer)
        return Editor(core: core, buffer: buffer, storage: storage)
    }

    private func offered(
        _ text: String, isEditable: Bool = true, isComposing: Bool = false, length: Int = 0, behindCaret: Int = 0,
        configuration: EditorConfiguration = EditorConfiguration()
    ) -> TypingCompletion {
        let editor = editor(text, configuration: configuration)
        return editor.core.typingCompletion(
            at: NSRange(location: (text as NSString).length - length - behindCaret, length: length),
            isEditable: isEditable, isComposing: isComposing)
    }

    private func titles(_ completion: TypingCompletion) -> [String] {
        guard case .list(_, let rows) = completion else { return [] }
        return rows.map(\.title)
    }

    @Test func aLinkATagAndTheSlashMenuGiveAList() {
        #expect(titles(offered("[[Pl")) == ["Plan"])
        #expect(titles(offered("a #wo")) == ["#work"])
        #expect(!titles(offered("/")).isEmpty)
    }

    @Test func aDateIsNeverAList() {
        guard case .date = offered("due @tom") else {
            Issue.record("expected the date")
            return
        }
    }

    @Test func nothingIsOfferedWhileAWordIsComposedOverASelectionOrReadOnly() {
        #expect(offered("[[Pl", isComposing: true) == .none)
        #expect(offered("[[Pl", isEditable: false) == .none)
        #expect(offered("[[Pl", length: 1) == .none)
    }

    @Test func nothingIsOfferedInCodeOrInACommentOrPlainText() {
        #expect(offered("```\n[[Pl") == .none)
        #expect(offered("`x /`", behindCaret: 1) == .none)
        #expect(offered("%% /%%", behindCaret: 2) == .none)
        #expect(offered("[[Pl", configuration: EditorConfiguration(isPlainText: true)) == .none)
    }

    @Test func aBadgeTypedByHandIsOfferedOnlyInPlainText() {
        #expect(offered("---\na: [x]{\n---", behindCaret: 4) == .none)
        #expect(offered("`[x]{`", behindCaret: 1) == .none)
        #expect(offered("%% [x]{ %%", behindCaret: 3) == .none)
        #expect(titles(offered("[x]{.bl")).count == 1)
        #expect(titles(offered("| a |\n| --- |\n| [x]{")).count == BadgeColor.allCases.count)
        for text in [
            "```\n[x]{", "> [!tip]{", "- [a]{", "[a]: http://a\n\n[a]{",
        ] {
            let found = offered(text)
            if text == "- [a]{" {
                #expect(titles(found).count == BadgeColor.allCases.count, "\(text)")
            } else {
                #expect(found == .none, "\(text)")
            }
        }
    }

    @Test func theSlashMenuOffersTheBadgesOfTheVaultBehindTheNewOne() throws {
        let editor = editor("/badge")
        let session = editor.core.session
        session.badgeProvider = { [EditorBadge(text: "done", color: .green), EditorBadge(text: "done", color: .red)] }
        let rows = try #require(session.suggestions(at: 6)).suggestions
        #expect(rows.first?.insertText == "badge")
        #expect(rows.dropFirst().map(\.kind) == [.usedBadge(.green), .usedBadge(.red)])
        #expect(rows.last?.chipColor == .red)
        #expect(Set(rows.map(\.id)).count == rows.count)
        // A bare `/` is the menu of commands only.
        let bare = self.editor("/")
        bare.core.session.badgeProvider = { [EditorBadge(text: "done", color: .green)] }
        let all = try #require(bare.core.session.suggestions(at: 1)).suggestions
        #expect(all.allSatisfy { $0.kind == .command })
    }

    @Test func aBadgeOfTheVaultIsWrittenWhole() {
        let edit = BadgeCommands.badge(text: "done", color: .green, over: NSRange(location: 2, length: 4))
        #expect(edit.replacement == "[done]{.badge .green}")
        #expect(edit.selection == NSRange(location: 2 + 21, length: 0))
    }

    @Test func aSelectionInsideAnAddressTakesNoBadge() {
        for text in ["https://example.com", "<https://example.com>"] {
            let core = editor(text).core
            #expect(core.highlight.excludesBadge(in: (text as NSString).range(of: "example")), "\(text)")
        }
        let core = editor("an example").core
        #expect(!core.highlight.excludesBadge(in: NSRange(location: 3, length: 7)))
    }

    @Test func theListStaysOnlyInTheSameCompletion() {
        let context = LinkCompletionContext(
            stage: .note, isEmbed: false, query: "a", range: NSRange(location: 2, length: 1), trailing: .open)
        var typedOn = context
        typedOn.query = "ab"
        typedOn.range.length = 2
        #expect(context.continues(in: typedOn))
        var elsewhere = context
        elsewhere.range.location = 9
        #expect(!context.continues(in: elsewhere))
        var heading = context
        heading.stage = .heading(note: "a")
        #expect(!context.continues(in: heading))
    }

    @Test func theAttachmentCommandNeedsAPicker() {
        let editor = editor("/")
        let session = editor.core.session
        func ids() -> [String] { session.suggestions(at: 1)?.suggestions.map(\.insertText) ?? [] }
        let without = ids()
        #expect(!without.contains("attachment"))
        session.attachmentPicker = {}
        let with = ids()
        // The rest of the menu is the same, in the same order.
        #expect(with.filter { $0 != "attachment" } == without)
        #expect(with.contains("attachment"))
        session.hasAttachmentPicker = { false }
        #expect(ids() == without)
    }
}

@MainActor @Suite struct SuggestionListLayoutTests {
    private let visible = CGRect(x: 0, y: 100, width: 800, height: 600)

    @Test func theListIsAsHighAsItsRowsAndGroupLines() {
        let height = SuggestionListLayout.height(
            rows: 3, separators: [2], rowHeight: 40, separatorHeight: 9, maxHeight: 500)
        #expect(height == 129)
    }

    @Test func theListIsCutButKeepsOneRow() {
        #expect(
            SuggestionListLayout.height(rows: 30, separators: [], rowHeight: 40, separatorHeight: 9, maxHeight: 100)
                == 100)
        #expect(
            SuggestionListLayout.height(rows: 30, separators: [], rowHeight: 140, separatorHeight: 9, maxHeight: 100)
                == 140)
    }

    @Test func thePopupStandsUnderTheCaretOrAboveIt() {
        let size = CGSize(width: 360, height: 200)
        let caret = CGRect(x: 100, y: 200, width: 2, height: 20)
        #expect(
            SuggestionListLayout.popupFrame(caret: caret, visible: visible, size: size)
                == CGRect(x: 100, y: 222, width: 360, height: 200))
        let low = CGRect(x: 700, y: 650, width: 2, height: 20)
        #expect(
            SuggestionListLayout.popupFrame(caret: low, visible: visible, size: size)
                == CGRect(x: 432, y: 448, width: 360, height: 200))
    }

    @Test func thePopupIsCutToTheRoomItHas() {
        let small = CGRect(x: 0, y: 0, width: 300, height: 100)
        let caret = CGRect(x: 10, y: 20, width: 2, height: 20)
        let frame = SuggestionListLayout.popupFrame(caret: caret, visible: small, size: CGSize(width: 360, height: 200))
        #expect(frame == CGRect(x: 8, y: 42, width: 284, height: 58))
    }

    @Test func theRowsOfABadgeAreTheColorsAndRemove() {
        let rows = LinkSuggestion.badgeRows()
        #expect(rows.map(\.insertText) == BadgeColor.allCases.map(\.rawValue) + ["remove"])
        #expect(rows.last?.kind == .badgeRemove)
    }

    @Test func theSelectionStaysOnlyWhileTheFirstRowDoes() {
        let model = CompletionPopupModel()
        let rows = [LinkSuggestion(kind: .note, title: "a"), LinkSuggestion(kind: .note, title: "b")]
        model.show(rows)
        model.move(by: 1)
        model.show(rows)
        #expect(model.selected == 1)
        model.show(rows.reversed())
        #expect(model.selected == 0)
        model.move(by: 1)
        model.show(rows.reversed(), keepingSelection: false)
        #expect(model.selected == 0)
    }

    @Test func theAnnouncementSaysHowManyThereAre() {
        let rows = (1...5).map { LinkSuggestion(kind: .note, title: "n\($0)") }
        let message = CompletionPopupModel.announcement(of: rows) ?? ""
        #expect(message.contains("5"))
        #expect(!message.contains("completion.count"))
        #expect(message.hasSuffix(": n1"))
        #expect(CompletionPopupModel.announcement(of: []) == nil)
    }

    @Test func aListOpenedAgainStartsAtItsFirstRow() {
        let model = CompletionPopupModel()
        let rows = [LinkSuggestion(kind: .note, title: "a"), LinkSuggestion(kind: .note, title: "b")]
        model.show(rows)
        model.move(by: 1)
        model.clear()
        model.show(rows)
        #expect(model.selected == 0)
    }
}
#endif
