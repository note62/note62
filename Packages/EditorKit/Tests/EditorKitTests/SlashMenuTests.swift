import Foundation
import Testing

@testable import EditorKit

private func slash(_ marked: String) -> SlashContext? {
    let caret = (marked as NSString).range(of: "‸").location
    return SlashMenu.context(in: marked.replacingOccurrences(of: "‸", with: "") as NSString, caret: caret)
}

private func ids(_ query: String, lineStart: Bool = true, templates: [SlashTemplate] = []) -> [String] {
    SlashMenu.items(matching: query, isLineStart: lineStart, templates: templates).map(\.id)
}

@Suite struct SlashContextTests {
    @Test func opensAtTheStartOfALineAndBehindABlank() throws {
        let start = try #require(slash("/‸"))
        #expect(start.range == NSRange(location: 0, length: 1))
        #expect(start.query == "")
        #expect(start.isLineStart)
        let later = try #require(slash("hello /nad‸"))
        #expect(later.range == NSRange(location: 6, length: 4))
        #expect(later.query == "nad")
        #expect(!later.isLineStart)
        #expect(try #require(slash("a\n  /‸")).isLineStart)
    }

    @Test func staysClosedInWordsPathsAndAddresses() {
        #expect(slash("a/‸") == nil)
        #expect(slash("a/b‸") == nil)
        #expect(slash("https://‸") == nil)
        #expect(slash("see docs/uvod‸") == nil)
        #expect(slash("//‸") == nil)
        #expect(slash("(/‸") == nil)
    }

    @Test func closesBehindABlankOrALongWord() {
        #expect(slash("/nadpis 1‸") == nil)
        #expect(slash("/abcdefghijklmnopqrstuvwxyz‸") == nil)
        #expect(slash("/a-b‸") == nil)
    }

    @Test func keepsDiacriticsInTheQuery() throws {
        #expect(try #require(slash("/štítek‸")).query == "štítek")
    }
}

private func separators(_ query: String, lineStart: Bool = true, templates: [SlashTemplate] = []) -> Set<Int> {
    SlashMenu.separators(
        in: SlashMenu.items(matching: query, isLineStart: lineStart, templates: templates).map { Optional($0.group) })
}

@Suite struct SlashGroupsTests {
    @Test func everyCommandHasTheGroupOfTheDesign() {
        let groups = Dictionary(uniqueKeysWithValues: SlashMenu.items.map { ($0.id, $0.group) })
        #expect(groups["h1"] == .headings && groups["h3"] == .headings)
        #expect(groups["task"] == .lists && groups["numbers"] == .lists)
        #expect(groups["quote"] == .blocks && groups["plantuml"] == .blocks && groups["toc"] == .blocks)
        #expect(groups["date"] == .inserts && groups["badge"] == .inserts && groups["link"] == .inserts)
    }

    @Test func theAttachmentCommandIsFoundByItsKeywordsInBothLanguages() {
        for query in ["priloha", "příloha", "soubor", "obrazek", "obrázek", "pdf", "attachment", "file", "image"] {
            #expect(ids(query).contains("attachment"), "\(query)")
        }
        // inline: it is offered behind text too
        #expect(ids("attach", lineStart: false) == ["attachment"])
    }

    @Test func theAttachmentCommandOpensThePickerAndInsertsNothing() throws {
        let item = try #require(SlashMenu.items.first { $0.id == "attachment" })
        #expect(item.followUp == .attachment)
        #expect(item.symbol == .attachment)
        #expect(item.group == .inserts)
        let context = try #require(slash("a /pri‸"))
        let edit = SlashMenu.edit(accepting: item, in: context)
        #expect(edit.range == context.range)
        #expect(edit.replacement.isEmpty)
        #expect(edit.selection == NSRange(location: 2, length: 0))
    }

    @MainActor @Test func pickedAttachmentsAreInsertedAtTheCaret() {
        let edit = EditorSession.insertion(of: "![[a.png]]\n[[b.zip]]", over: NSRange(location: 3, length: 0))
        #expect(edit.range == NSRange(location: 3, length: 0))
        #expect(edit.replacement == "![[a.png]]\n[[b.zip]]")
        #expect(edit.selection == NSRange(location: 3 + 20, length: 0))
    }

    @Test func theMenuIsOrderedByGroup() {
        let groups = SlashMenu.items.map(\.group)
        #expect(groups == groups.sorted())
    }

    @Test func plantUMLComesRightBehindMermaid() {
        let all = ids("")
        #expect(all.firstIndex(of: "plantuml") == (all.firstIndex(of: "mermaid") ?? -2) + 1)
    }

    @Test func plantUMLIsFoundByItsNameAndKeywords() {
        #expect(ids("uml") == ["plantuml"])
        #expect(ids("plant") == ["plantuml"])
        #expect(ids("diagram") == ["mermaid", "plantuml"])
        #expect(ids("graf").contains("plantuml"))
    }

    @Test func theEmptyQueryHasALineBetweenEveryTwoGroups() {
        let all = ids("")
        let expected = Set(
            [("h3", "task"), ("numbers", "quote"), ("toc", "date")].compactMap { before, after in
                all.firstIndex(of: after).flatMap { $0 - 1 == all.firstIndex(of: before) ? $0 : nil }
            })
        #expect(expected.count == 3)
        #expect(separators("") == expected)
    }

    @Test func templatesFormALastGroup() {
        let all = ids("", templates: [SlashTemplate(name: "A", path: "T/A.md")])
        #expect(all.last == "template:T/A.md")
        #expect(separators("", templates: [SlashTemplate(name: "A", path: "T/A.md")]).contains(all.count - 1))
    }

    @Test func aFilterThatKeepsTheOrderKeepsTheLines() {
        // "list" finds the lists by name and "Link to a note" nowhere: only one group, no line
        #expect(separators("seznam").isEmpty)
        // "nadpis" and "poznamk": headings, then a callout (blocks) and a link (inserts) by keyword or name
        let found = ids("poznamk")
        #expect(found == ["callout-note", "link"])
        #expect(separators("poznamk") == [1])
    }

    @Test func aFilterThatBreaksTheOrderHasNoLines() {
        // "nadpis" matches the headings by name; by name "Dnešní datum" does not start with "d" of "diagram"…
        // "t" lists names starting with t first (Task, Table, Tip…), the keyword matches follow out of order
        let found = SlashMenu.items(matching: "t", isLineStart: true)
        let groups = found.map(\.group)
        #expect(groups != groups.sorted())
        #expect(separators("t").isEmpty)
    }

    @Test func midLineThereIsOnlyOneGroup() {
        #expect(separators("", lineStart: false).isEmpty)
        #expect(Set(SlashMenu.items(matching: "", isLineStart: false).map(\.group)) == [.inserts])
    }

    @Test func otherSuggestionsNeverGetALine() {
        #expect(SlashMenu.separators(in: [nil, nil, nil]).isEmpty)
        #expect(SlashMenu.separators(in: [.lists, nil]).isEmpty)
    }
}

@Suite struct SlashItemsTests {
    @Test func everyRequiredCommandExists() {
        let all = Set(ids(""))
        for id in [
            "h1", "h2", "h3", "task", "bullets", "numbers", "quote", "callout-note", "callout-info", "callout-success",
            "callout-question", "callout-bug", "callout-example",
            "callout-quote", "callout-you", "callout-agent",
            "callout-custom", "table", "code", "mermaid",
            "plantuml", "math", "divider", "toc", "date", "badge", "link",
        ] {
            #expect(all.contains(id), "\(id)")
        }
    }

    @Test func filtersInCzechAndEnglishWithoutDiacritics() {
        #expect(ids("stit") == ["badge"])
        #expect(ids("štít") == ["badge"])
        #expect(ids("badge") == ["badge"])
        #expect(ids("ukol") == ["task"])
        #expect(ids("task") == ["task"])
        #expect(ids("DNES") == ["date"])
        #expect(ids("cislo") == ["numbers"])
        #expect(ids("nadpis").prefix(3) == ["h1", "h2", "h3"])
    }

    @Test func namesThatStartWithTheQueryComeFirst() {
        // "heading" starts "Heading 1", "table" is a keyword of nothing else: the names win over keywords
        #expect(ids("cal").first == "callout-note")
        #expect(ids("ta").first == "task" || ids("ta").first == "table")
    }

    @Test func behindTextOnlyInlineCommandsAreOffered() {
        #expect(Set(ids("", lineStart: false)) == ["date", "badge", "link", "attachment"])
        #expect(ids("nadpis", lineStart: false).isEmpty)
    }

    @Test func noMatchGivesAnEmptyList() {
        #expect(ids("zzzz").isEmpty)
    }

    @Test func templatesAreOfferedAtTheStartOfALineOnly() {
        let templates = [SlashTemplate(name: "Schůzka", path: "Templates/Schuzka.md")]
        #expect(ids("schuz", templates: templates) == ["template:Templates/Schuzka.md"])
        #expect(ids("sablona", templates: templates) == ["template:Templates/Schuzka.md"])
        #expect(ids("schuz", lineStart: false, templates: templates).isEmpty)
        #expect(!ids("", templates: []).contains { $0.hasPrefix("template:") })
    }

    /// The strings of one language folder of the resources (what the bundle picks for that language).
    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    @Test func titleComesFromTheLocalizationResources() throws {
        let badge = try #require(SlashMenu.items.first { $0.id == "badge" })
        #expect(badge.title(bundle: try bundle("cs")) == "Štítek")
        #expect(badge.title(bundle: try bundle("en")) == "Badge")
    }

    @Test func everyCommandIsFoundByItsTitleInEveryLanguage() throws {
        #expect(Set(Bundle.module.localizations).isSuperset(of: ["en", "cs"]))
        for language in Bundle.module.localizations {
            let bundle = try bundle(language)
            for item in SlashMenu.items {
                let title = item.title(bundle: bundle)
                #expect(([item.english] + item.otherNames).contains(title), "\(item.id) \(language)")
                #expect(language != "en" || title == item.english, "\(item.id)")
                #expect(!item.keywords.contains { $0.contains("slash.") }, "\(item.id)")
            }
        }
    }

    @Test func theWordsOfEveryLanguageFindACommand() {
        for query in ["ukol", "úkol", "todo", "task"] { #expect(ids(query).contains("task"), "\(query)") }
        for query in ["rovnice", "equation", "latex"] { #expect(ids(query) == ["math"], "\(query)") }
    }

    @Test func aTemplateTitleIsALocalizedFormat() throws {
        let item = try #require(
            SlashMenu.items(
                matching: "", isLineStart: true, templates: [SlashTemplate(name: "Schůzka", path: "T/S.md")]
            ).last)
        #expect(item.title(bundle: try bundle("cs")) == "Šablona: Schůzka")
        #expect(item.title(bundle: try bundle("en")) == "Template: Schůzka")
    }
}

@Suite struct SlashEditTests {
    private func apply(_ id: String, in marked: String) throws -> String {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "") as NSString
        let context = try #require(SlashMenu.context(in: text, caret: caret))
        let item = try #require(SlashMenu.items.first { $0.id == id } ?? SlashMenu.items.first)
        let edit = SlashMenu.edit(accepting: item, in: context)
        let result = text.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return result.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "‸")
    }

    @Test func blocksReplaceTheSlashAndTheQuery() throws {
        #expect(try apply("h2", in: "/nad‸") == "## ‸")
        #expect(try apply("task", in: "text\n/uk‸") == "text\n- [ ] ‸")
        #expect(try apply("quote", in: "/‸") == "> ‸")
        #expect(try apply("callout-tip", in: "/‸") == "> [!tip]\n> ‸")
        for type in ["info", "success", "question", "bug", "example", "quote"] {
            #expect(try apply("callout-\(type)", in: "/‸") == "> [!\(type)]\n> ‸", Comment(rawValue: type))
        }
        #expect(try apply("callout-you", in: "/‸") == "> [!you]\n> ‸")
        #expect(try apply("callout-agent", in: "/‸") == "> [!agent]\n> ‸")
        // an own name: the caret is in the name
        #expect(try apply("callout-custom", in: "/vlas‸") == "> [!‸]\n> ")
        #expect(try apply("toc", in: "/‸") == "${toc}\n‸")
    }

    @Test func fencesPutTheCaretInside() throws {
        #expect(try apply("code", in: "/‸") == "```\n‸\n```")
        #expect(try apply("mermaid", in: "/‸") == "```mermaid\n‸\n```")
        #expect(try apply("plantuml", in: "/‸") == "```plantuml\n@startuml\n‸\n@enduml\n```")
        #expect(try apply("math", in: "/‸") == "$$\n‸\n$$")
    }

    @Test func tableHasTwoColumnsAndTheCaretInTheFirstHeader() throws {
        #expect(try apply("table", in: "/‸") == "| ‸ |  |\n| --- | --- |\n|  |  |")
    }

    @Test func inlineCommandsKeepTheTextBefore() throws {
        #expect(try apply("date", in: "meet /dne‸") == "meet @‸")
        #expect(try apply("link", in: "see /od‸") == "see [[‸]]")
        #expect(try apply("badge", in: "state /st‸") == "state [‸]{.badge .gray}")
    }
}

@Suite struct BadgeCommandsTests {
    private func span(_ marked: String) -> BadgeSpan? {
        let caret = (marked as NSString).range(of: "‸").location
        return BadgeCommands.span(in: marked.replacingOccurrences(of: "‸", with: "") as NSString, at: caret)
    }

    private func result(_ text: String, _ edit: TextEdit) -> String {
        let new = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return new.replacingCharacters(in: NSRange(location: edit.selection.location, length: 0), with: "‸")
    }

    @Test func findsABadgeAndItsColor() throws {
        let found = try #require(span("a [do‸ne]{.badge .green} b"))
        #expect(found.range == NSRange(location: 2, length: 21))
        #expect(found.textRange == NSRange(location: 3, length: 4))
        #expect(found.color == .green)
        #expect(try #require(span("[x]{.badge}‸")).color == .gray)
        #expect(try #require(span("‸[x]{.badge .red}")).color == .red)
    }

    @Test func otherSpansAndBracesAreNotBadges() {
        #expect(span("[x]{.note .red}‸") == nil)
        #expect(span("[[link]]‸") == nil)
        #expect(span("[x](url)‸") == nil)
        #expect(span("x ‸ [a]{.badge}") == nil)
    }

    @Test func insertsAnEmptyBadgeWithTheCaretInside() {
        let edit = BadgeCommands.insert(color: .blue, in: "ab" as NSString, selection: NSRange(location: 1, length: 0))
        #expect(result("ab", edit) == "a[‸]{.badge .blue}b")
    }

    @Test func wrapsTheSelectedText() {
        let edit = BadgeCommands.insert(
            color: .red, in: "a done b" as NSString, selection: NSRange(location: 2, length: 4))
        #expect(result("a done b", edit) == "a [done]{.badge .red}‸ b")
        // a selection with brackets or lines is not wrapped
        let multi = BadgeCommands.insert(
            color: .red, in: "a\nb" as NSString, selection: NSRange(location: 0, length: 3))
        #expect(multi.replacement == "[]{.badge .red}")
    }

    @Test func recolorsAndKeepsOtherClasses() throws {
        let text = "[x]{.badge .green .big} y"
        let found = try #require(BadgeCommands.span(in: text as NSString, at: 1))
        #expect(
            result(text, BadgeCommands.recolor(found, to: .purple, in: text as NSString))
                == "[x‸]{.badge .big .purple} y")
        let plain = "[x]{.badge}"
        let gray = try #require(BadgeCommands.span(in: plain as NSString, at: 0))
        #expect(
            result(plain, BadgeCommands.recolor(gray, to: .orange, in: plain as NSString)) == "[x‸]{.badge .orange}")
    }

    @Test func removeKeepsTheText() throws {
        let text = "a [done]{.badge .green} b"
        let found = try #require(BadgeCommands.span(in: text as NSString, at: 4))
        #expect(result(text, BadgeCommands.remove(found, in: text as NSString)) == "a done‸ b")
    }
}

#if canImport(AppKit)
import AppKit

@MainActor @Suite struct SlashCompletionInCodeTests {
    @MainActor private func controller(_ text: String) -> EditorController {
        let session = EditorSession(text: text, clock: ManualClock())
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        controller.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        keepAlive.append(window)
        return controller
    }

    @MainActor private func type(_ controller: EditorController, _ text: String) async {
        controller.textView.insertText(text, replacementRange: controller.textView.selectedRange())
        for _ in 0..<3 { await Task.yield() }
    }

    @Test func aSlashInPlainTextOpensTheMenu() async {
        let controller = controller("text ")
        await type(controller, "/")
        #expect(controller.popup != nil)
    }

    @Test func aSlashInAClosedCommentDoesNot() async {
        let controller = controller("%% note  %%")
        controller.textView.setSelectedRange(NSRange(location: 8, length: 0))
        await type(controller, "/")
        #expect(controller.popup == nil)
    }

    @Test func aSlashInInlineCodeDoesNot() async {
        let controller = controller("`a  b`")
        controller.textView.setSelectedRange(NSRange(location: 3, length: 0))
        await type(controller, "/")
        #expect(controller.popup == nil)
    }
}

@MainActor @Suite struct SlashPopupGroupsTests {
    private func model(_ query: String) -> CompletionPopupModel {
        let model = CompletionPopupModel()
        model.suggestions = SlashMenu.items(matching: query, isLineStart: true).map {
            LinkSuggestion(kind: .command, title: $0.id, insertText: $0.id, symbol: $0.symbol, group: $0.group)
        }
        return model
    }

    @Test func movingTheSelectionVisitsEveryCommandAndNeverALine() {
        let model = model("")
        var visited: [String] = []
        for _ in model.suggestions {
            visited.append(model.suggestions[model.selected].insertText)
            model.move(by: 1)
        }
        #expect(visited == model.suggestions.map(\.insertText))
        #expect(model.selected == 0)
        model.move(by: -1)
        #expect(model.suggestions[model.selected].insertText == model.suggestions.last?.insertText)
    }

    @Test func theHeightCountsTheLinesOfTheVisibleRows() {
        let view = CompletionPopupView(frame: .zero)
        view.model.suggestions = model("").suggestions
        let rows = CompletionPopupView.visibleRows
        let lines = view.model.separators.filter { $0 < rows }.count
        #expect(lines == 2)
        let expected = CGFloat(rows) * CompletionPopupView.rowHeight + 2 * CompletionPopupView.separatorHeight + 8
        #expect(view.height == expected)
    }

    @Test func otherSuggestionsKeepTheirHeight() {
        let view = CompletionPopupView(frame: .zero)
        view.model.suggestions = (0..<3).map { LinkSuggestion(kind: .note, title: "n\($0)") }
        #expect(view.model.separators.isEmpty)
        #expect(view.height == 3 * CompletionPopupView.rowHeight + 8)
    }
}

@MainActor private var keepAlive: [NSWindow] = []
#endif
