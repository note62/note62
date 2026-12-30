import Foundation
import Testing

@testable import PreviewKit

/// What the context menu of the preview offers for a spot of the page, and how the bridge reads the description.
@Suite(.timeLimit(.minutes(3))) struct PreviewMenuTests {
    private let task = PreviewMenuContext.Task(state: .progress, target: .line(4))
    private let web = PreviewMenuLink.web(URL(string: "https://example.com/a")!)

    @Test func plainTextOffersOnlyEditNote() {
        #expect(PreviewMenu.items(for: PreviewMenuContext()) == [.editNote])
    }

    @Test func aTaskOffersEveryStateAndChecksTheCurrentOne() {
        let items = PreviewMenu.items(for: PreviewMenuContext(task: task))
        #expect(
            items == [
                .taskState(.open, isCurrent: false), .taskState(.progress, isCurrent: true),
                .taskState(.done, isCurrent: false), .taskState(.cancelled, isCurrent: false),
                .taskState(.postponed, isCurrent: false),
                .separator, .editNote,
            ])
    }

    // MARK: priority, repeat and due date

    private func submenus(_ details: PreviewTaskDetails) -> [PreviewTaskSubmenu: [PreviewTaskChoice]] {
        let context = PreviewMenuContext(task: .init(state: .open, target: .line(1), details: details))
        var result: [PreviewTaskSubmenu: [PreviewTaskChoice]] = [:]
        for case .taskSubmenu(let kind, let choices) in PreviewMenu.items(for: context) { result[kind] = choices }
        return result
    }

    @Test func aTaskWithDetailsOffersThreeSubmenusAfterTheStates() {
        let context = PreviewMenuContext(task: .init(state: .open, target: .line(1), details: PreviewTaskDetails()))
        let items = PreviewMenu.items(for: context)
        #expect(items.count == 11)  // 5 states, 3 submenus, "Edit Note" and 2 separators
        #expect(items[5] == .separator && items[9] == .separator && items[10] == .editNote)
        let kinds = items.compactMap { item -> PreviewTaskSubmenu? in
            if case .taskSubmenu(let kind, _) = item { kind } else { nil }
        }
        #expect(kinds == [.priority, .recurrence, .due])
    }

    @Test func theCurrentPriorityRepeatAndDueAreChecked() {
        let details = PreviewTaskDetails(priority: .medium, recurrence: .weekly, due: .tomorrow)
        let menus = submenus(details)
        #expect(menus[.priority]?.filter(\.isCurrent).map(\.change) == [.priority(.medium)])
        #expect(menus[.recurrence]?.filter(\.isCurrent).map(\.change) == [.recurrence(.weekly)])
        #expect(menus[.due]?.filter(\.isCurrent).map(\.change) == [.due(.tomorrow)])
        #expect(menus[.priority]?.map(\.change) == PreviewTaskPriority.allCases.map { .priority($0) })
        #expect(menus[.due]?.count == 4)
    }

    /// The repeat offers the quick choices of the date picker and "Custom…"; nothing written by hand, nothing extra.
    @Test func theRepeatOffersTheQuickChoicesAndCustom() throws {
        let choices = try #require(submenus(PreviewTaskDetails())[.recurrence])
        let expected: [PreviewTaskRecurrence] = [.none, .daily, .weekdays, .weekly, .monthly, .yearly, .custom]
        #expect(choices.map(\.change) == expected.map { .recurrence($0) })
        #expect(choices.filter(\.isCurrent).map(\.change) == [.recurrence(.none)])
        #expect(choices.allSatisfy { $0.customTitle == nil })
        let weekdays = try #require(submenus(PreviewTaskDetails(recurrence: .weekdays))[.recurrence])
        #expect(weekdays.filter(\.isCurrent).map(\.change) == [.recurrence(.weekdays)])
    }

    /// A repeat written by hand is one more checked entry before "Custom…"; both open the editor.
    @Test func aRepeatWrittenByHandIsOneMoreCheckedChoice() throws {
        let menus = submenus(PreviewTaskDetails(customRecurrence: "Every 2 weeks"))
        let choices = try #require(menus[.recurrence])
        #expect(choices.count == 8)
        #expect(choices.filter(\.isCurrent).map(\.customTitle) == ["Every 2 weeks"])
        #expect(choices[6] == PreviewTaskChoice(.recurrence(.custom), isCurrent: true, customTitle: "Every 2 weeks"))
        #expect(choices[7] == PreviewTaskChoice(.recurrence(.custom), isCurrent: false))
        #expect(choices.first { $0.change == .recurrence(.none) }?.isCurrent == false)
    }

    @Test func separatorsGroupTheRepeatLikeTheDatePicker() throws {
        let choices = try #require(submenus(PreviewTaskDetails(customRecurrence: "Every 2 weeks"))[.recurrence])
        let ends = choices.indices.filter { index in
            PreviewMenu.endsGroup(
                choices[index].change, before: choices.indices.contains(index + 1) ? choices[index + 1].change : nil)
        }
        #expect(ends == [0, 5])
        #expect(PreviewMenu.endsGroup(.priority(.none), before: .priority(.low)))
        #expect(!PreviewMenu.endsGroup(.due(.today), before: .due(.tomorrow)))
    }

    @Test func aDueDateThatIsNoQuickChoiceChecksNothing() {
        let menus = submenus(PreviewTaskDetails(due: nil))
        #expect(menus[.due]?.contains(where: \.isCurrent) == false)
        #expect(submenus(PreviewTaskDetails())[.due]?.filter(\.isCurrent).map(\.change) == [.due(.none)])
    }

    @Test func everyChoiceHasATitleInEveryLanguage() {
        let changes: [PreviewTaskChange] =
            PreviewTaskPriority.allCases.map { .priority($0) } + PreviewTaskRecurrence.allCases.map { .recurrence($0) }
            + PreviewTaskDue.allCases.map { .due($0) }
        var keys = changes.map(PreviewController.titleKey(of:))
        keys += PreviewTaskSubmenu.allCases.map { "menu.task.\($0.rawValue)" }
        for language in Bundle.module.localizations {
            let path = Bundle.module.path(forResource: language, ofType: "lproj")
            let bundle = path.flatMap { Bundle(path: $0) }
            for key in keys {
                let text = bundle?.localizedString(forKey: key, value: "MISSING", table: nil)
                #expect(text != "MISSING", "\(language) \(key)")
            }
        }
    }

    @Test func aLinkOffersOpenAndCopy() {
        #expect(PreviewMenu.items(for: PreviewMenuContext(link: web)) == [.openLink, .copyLink, .separator, .editNote])
    }

    @Test func anImageAndASelectionOfferCopy() {
        let image = URL(string: "note62://vault/a.png")!
        #expect(PreviewMenu.items(for: PreviewMenuContext(image: image)) == [.copyImage, .separator, .editNote])
        #expect(
            PreviewMenu.items(for: PreviewMenuContext(hasSelection: true))
                == [.copySelection, .copyMarkdown, .separator, .editSelection])
        #expect(
            PreviewMenu.items(for: PreviewMenuContext(image: image, hasSelection: true))
                == [.copyImage, .copySelection, .copyMarkdown, .separator, .editSelection])
    }

    @Test func everythingTogetherIsSeparatedIntoGroupsWithoutDoubleSeparators() {
        let context = PreviewMenuContext(
            task: task, link: web, image: URL(string: "https://e.com/i.png"), hasSelection: true)
        let items = PreviewMenu.items(for: context)
        #expect(items.count == 14)  // 5 states, 2 for the link, 3 copies, "Edit Selection" and 3 separators
        #expect(items.first != .separator && items.last == .editSelection)
        for (before, after) in zip(items, items.dropFirst()) { #expect(!(before == .separator && after == .separator)) }
        #expect(items.filter { $0 == .separator }.count == 3)
    }

    @Test func copyLinkGivesTheAddressOrTheWikiLink() {
        #expect(web.copyText == "https://example.com/a")
        #expect(PreviewMenuLink.note(path: "A.md", target: "A", fragment: "", atLine: nil).copyText == "[[A]]")
        #expect(PreviewMenuLink.note(path: nil, target: "A", fragment: "Sekce", atLine: nil).copyText == "[[A#Sekce]]")
    }

    // MARK: the message of the page

    private func parse(_ body: [String: Any]) -> (PreviewMenuContext, DocumentStamp)? {
        var body = body
        body["type"] = "contextMenu"
        body["rev"] = 3
        body["note"] = "N.md"
        if case .contextMenu(let context, let stamp)? = BridgeMessage.parse(body, isMainFrame: true) {
            return (context, stamp)
        }
        return nil
    }

    @Test func aTaskMessageIsReadWithItsStamp() throws {
        let parsed = try #require(parse(["selection": false, "line": 4, "task": ["state": "done", "line": 4]]))
        #expect(parsed.0.task == .init(state: .done, target: .line(4)))
        #expect(parsed.0.line == 4)
        #expect(parsed.1 == DocumentStamp(revision: 3, note: "N.md"))
    }

    @Test func aTaskOfAViewCarriesItsNoteAndSource() throws {
        let task: [String: Any] = ["state": "open", "path": "A/B.md", "line": 7, "source": "- [ ] x"]
        let parsed = try #require(parse(["selection": true, "task": task]))
        #expect(parsed.0.task == .init(state: .open, target: .viewTask(path: "A/B.md", line: 7, source: "- [ ] x")))
        #expect(parsed.0.hasSelection)
        #expect(parse(["selection": false, "task": ["state": "open", "path": "../x.md", "line": 1]])?.0.task == nil)
    }

    @Test func forgedPartsAreDroppedAndTheRestKept() throws {
        let forged = try #require(
            parse([
                "selection": false, "line": -1, "task": ["state": "evil", "line": 1],
                "link": ["url": "file:///etc/passwd"],
                "image": "file:///etc/passwd",
            ]))
        #expect(forged.0 == PreviewMenuContext())
        #expect(parse(["line": 1]) == nil)  // no `selection`
        #expect(parse(["selection": false, "task": ["state": "done", "line": 2.5]])?.0.task == nil)
    }

    @Test func linksAndImagesAreChecked() throws {
        let context = try #require(
            parse(["selection": false, "link": ["url": "https://example.com/x"], "image": "note62://vault/a%20b.png"]))
        #expect(context.0.link == .web(URL(string: "https://example.com/x")!))
        #expect(context.0.image == URL(string: "note62://vault/a%20b.png"))
        let note = try #require(
            parse(["selection": false, "link": ["target": "A", "path": "A.md", "fragment": "S", "atLine": 3]]))
        #expect(note.0.link == .note(path: "A.md", target: "A", fragment: "S", atLine: 3))
        #expect(
            parse(["selection": false, "link": ["target": "A", "path": "/abs.md", "fragment": ""]])?.0.link == nil)
        #expect(BridgeMessage.imageURL("note62://app/preview.js") == nil)
        #expect(BridgeMessage.imageURL("javascript:alert(1)") == nil)
        #expect(BridgeMessage.imageURL("data:image/png;base64,AAAA") == nil)
    }

    @Test func aSubframeCannotAskForTheMenu() {
        let body: [String: Any] = ["type": "contextMenu", "selection": false, "rev": 1, "note": "a.md"]
        #expect(BridgeMessage.parse(body, isMainFrame: false) == nil)
    }
}
