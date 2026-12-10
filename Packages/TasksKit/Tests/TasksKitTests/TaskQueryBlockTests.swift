import Foundation
import Testing

@testable import TasksKit

private func parse(_ body: String) -> Result<TaskQuery, TaskQueryError> { TaskQuery.parse(block: body) }

private func failure(_ body: String) -> TaskQueryError? {
    if case .failure(let error) = parse(body) { return error }
    return nil
}

private func query(_ body: String) -> TaskQuery? {
    if case .success(let query) = parse(body) { return query }
    return nil
}

@Test func parsesTheExamplesOfTheDocs() {
    #expect(query("view: today") == TaskQuery(view: .today))
    #expect(
        query("view: tag\ntag: kolo\nfolder: Projects\ninclude: done\n")
            == TaskQuery(view: .tag, folder: "Projects", tag: "kolo", include: [.done]))
}

@Test func parsesEveryKey() {
    let all = query("view: upcoming\nfolder: /A/B/\ntag: #x-y/z\npriority: !!\ninclude: done, cancelled\nlimit: 5\n")
    #expect(
        all
            == TaskQuery(
                view: .upcoming, folder: "A/B", tag: "x-y/z", priority: .medium, include: [.done, .cancelled],
                limit: 5))
    for view in TaskView.allCases {
        #expect(query("view: \(view.rawValue)\ntag: t")?.view == view)
    }
    #expect(query("view: today\npriority: high")?.priority == .high)
    #expect(query("view: today\npriority: !")?.priority == .low)
    #expect(query("view: today\npriority: 2")?.priority == .medium)
    #expect(query("view: today\ninclude: cancelled,done")?.include == [.done, .cancelled])
    #expect(query("view: today\ninclude: done, done")?.include == [.done])
}

@Test func toleratesWhitespaceBlankLinesAndLineEndings() {
    #expect(query("\n  view :   today  \n\n\t\n") == TaskQuery(view: .today))
    #expect(query("view: today\r\nlimit: 3\r\n") == TaskQuery(view: .today, limit: 3))
    #expect(query("view: today\rlimit: 3\r") == TaskQuery(view: .today, limit: 3))
    #expect(query("view:today") == TaskQuery(view: .today))
    #expect(query("view: today\nfolder: Složka s mezerou/Čeština\n")?.folder == "Složka s mezerou/Čeština")
}

@Test func unknownKeyIsAnErrorWithPosition() {
    let error = failure("view: today\n  colour: red\n")
    #expect(error == TaskQueryError(kind: .unknownKey("colour"), line: 2, column: 3))
    #expect(error?.description == "2:3: unknown key `colour`")
    #expect(failure("View: today")?.kind == .unknownKey("View"))
    #expect(failure("sort: due\nview: today")?.kind == .unknownKey("sort"))
    #expect(failure("# comment\nview: today")?.kind == .malformedLine)
}

@Test func duplicateKeysAreErrors() {
    #expect(failure("view: today\nview: done") == TaskQueryError(kind: .duplicateKey("view"), line: 2, column: 1))
    #expect(failure("view: today\nlimit: 1\nlimit: 2")?.kind == .duplicateKey("limit"))
    #expect(failure("view: today\ntag: a\ntag: a")?.kind == .duplicateKey("tag"))
}

@Test func emptyValuesAreErrors() {
    #expect(failure("view:") == TaskQueryError(kind: .emptyValue(key: "view"), line: 1, column: 6))
    #expect(
        failure("view: today\nfolder:   \n") == TaskQueryError(kind: .emptyValue(key: "folder"), line: 2, column: 8))
    #expect(failure("view: today\r\ntag:\r\n")?.kind == .emptyValue(key: "tag"))
    #expect(failure("view: today\ninclude:")?.kind == .emptyValue(key: "include"))
}

@Test func malformedLinesAreErrors() {
    #expect(failure("today") == TaskQueryError(kind: .malformedLine, line: 1, column: 1))
    #expect(failure("view: today\n   : x")?.kind == .malformedLine)
    #expect(failure("view: today\n  nonsense")?.column == 3)
}

@Test func invalidValuesAreErrors() {
    #expect(failure("view: now") == TaskQueryError(kind: .invalidValue(key: "view"), line: 1, column: 7))
    #expect(failure("view: Today")?.kind == .invalidValue(key: "view"))
    #expect(failure("view: today\nfolder: /")?.kind == .invalidValue(key: "folder"))
    #expect(failure("view: today\ntag: 1abc")?.kind == .invalidValue(key: "tag"))
    #expect(failure("view: today\ntag: a b")?.kind == .invalidValue(key: "tag"))
    #expect(failure("view: today\ntag: #")?.kind == .invalidValue(key: "tag"))
    #expect(failure("view: today\npriority: !!!!")?.kind == .invalidValue(key: "priority"))
    #expect(failure("view: today\npriority: 4")?.kind == .invalidValue(key: "priority"))
    #expect(failure("view: today\ninclude: open")?.kind == .invalidValue(key: "include"))
    #expect(failure("view: today\ninclude: done,")?.kind == .invalidValue(key: "include"))
    #expect(failure("view: today\nlimit: 0")?.kind == .invalidValue(key: "limit"))
    #expect(failure("view: today\nlimit: -1")?.kind == .invalidValue(key: "limit"))
    #expect(failure("view: today\nlimit: 1.5")?.kind == .invalidValue(key: "limit"))
    #expect(failure("view: today\nlimit: 99999999999999999999999")?.kind == .invalidValue(key: "limit"))
    #expect(failure("view: today\nlimit: \u{0661}\u{0662}")?.kind == .invalidValue(key: "limit"))
}

@Test func missingViewAndMissingTag() {
    #expect(failure("") == TaskQueryError(kind: .missingView, line: 1, column: 1))
    #expect(failure("\n\n")?.kind == .missingView)
    #expect(failure("limit: 3")?.kind == .missingView)
    #expect(failure("tag: a")?.kind == .missingView)
    #expect(failure("limit: 3\nview: tag") == TaskQueryError(kind: .missingTag, line: 2, column: 7))
    #expect(query("tag: a\nview: tag")?.tag == "a")
}

@Test func tagIsNormalizedToNFC() {
    #expect(query("view: tag\ntag: cafe\u{0301}")?.tag == "caf\u{00E9}")
}

// MARK: Blocks in a note

private func blocks(_ note: String) -> [TaskQueryBlock] { TaskQueryBlock.find(in: note) }

@Test func findsBlocks() {
    let note = "# T\n\n```tasks\nview: today\n```\n\ntext\n\n```tasks\nview: tag\ntag: kolo\ninclude: done\n```\n"
    let found = blocks(note)
    #expect(found.count == 2)
    #expect(found[0].startLine == 2 && found[0].endLine == 4)
    #expect(found[0].query == .success(TaskQuery(view: .today)))
    #expect(found[1].startLine == 8 && found[1].endLine == 12)
    #expect(found[1].query == .success(TaskQuery(view: .tag, tag: "kolo", include: [.done])))
}

@Test func fenceVariants() {
    #expect(blocks("~~~tasks\nview: today\n~~~\n").count == 1)
    #expect(blocks("````tasks\nview: today\n````\n").count == 1)
    #expect(blocks("```tasks\nview: today\n`````\n").count == 1)  // a longer closing fence closes
    #expect(blocks("   ```tasks\nview: today\n   ```\n").count == 1)  // up to three spaces
    #expect(blocks("```tasks   \nview: today\n```   \n").count == 1)
    #expect(blocks("    ```tasks\nview: today\n```\n").isEmpty)  // indented code
    #expect(blocks("```Tasks\nview: today\n```\n").isEmpty)
    #expect(blocks("```tasks extra\nview: today\n```\n").isEmpty)
    #expect(blocks("``tasks\nview: today\n``\n").isEmpty)
    #expect(blocks("```\nview: today\n```\n").isEmpty)
    #expect(blocks("```swift\nlet x = 1\n```\n```tasks\nview: done\n```").count == 1)
}

@Test func closingFenceMustMatch() {
    // a shorter or different closing fence does not close; the block runs to the matching one
    let found = blocks("````tasks\nview: today\n```\nlimit: 2\n````\n")
    #expect(found.count == 1)
    #expect(found[0].endLine == 4)
    #expect(found[0].query == .failure(TaskQueryError(kind: .malformedLine, line: 2, column: 1)))
    let mixed = blocks("```tasks\nview: today\n~~~\n```\n")
    #expect(mixed.count == 1 && mixed[0].endLine == 3)
    #expect(blocks("~~~tasks\nview: today\n```\n~~~\n")[0].endLine == 3)
    // a closing fence cannot carry an info string
    #expect(blocks("```tasks\nview: today\n```tasks\n").first?.endLine == 2)
}

@Test func tasksBlockInsideAnotherFenceIsAnExample() {
    let doc = "````markdown\n```tasks\nview: today\n```\n````\n\n```tasks\nview: done\n```\n"
    let found = blocks(doc)
    #expect(found.count == 1)
    #expect(found[0].startLine == 6)
    #expect(found[0].query == .success(TaskQuery(view: .done)))
    #expect(blocks("~~~\n```tasks\nview: today\n```\n~~~\n").isEmpty)
}

@Test func unclosedBlockRunsToTheEnd() {
    let found = blocks("text\n```tasks\nview: today\nlimit: 2")
    #expect(found.count == 1)
    #expect(found[0].startLine == 1 && found[0].endLine == 3)
    #expect(found[0].query == .success(TaskQuery(view: .today, limit: 2)))
    #expect(blocks("```tasks").first?.query == .failure(TaskQueryError(kind: .missingView, line: 1, column: 1)))
    #expect(blocks("```tasks")[0].endLine == 0)
}

@Test func blocksWithCRLFAndErrors() {
    let note = "a\r\n```tasks\r\nview: today\r\ncolour: red\r\n```\r\nb\r\n"
    let found = blocks(note)
    #expect(found.count == 1)
    #expect(found[0].startLine == 1 && found[0].endLine == 4)
    #expect(found[0].query == .failure(TaskQueryError(kind: .unknownKey("colour"), line: 2, column: 1)))
    #expect(blocks("```tasks\r\n```\r\n")[0].query == .failure(TaskQueryError(kind: .missingView, line: 1, column: 1)))
    #expect(blocks("").isEmpty)
    #expect(blocks("no blocks\n").isEmpty)
}

@Test func blockIsInertTextForTheTaskScanner() {
    let note = "```tasks\nview: today\n```\n- [ ] real @2026-12-10\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["real"])
}
