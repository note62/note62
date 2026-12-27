import Foundation
import Testing

@testable import PreviewKit

/// Everything the page can post is validated before the host sees it: raw HTML in a note can forge any message.
@Suite(.timeLimit(.minutes(3))) struct BridgeMessageTests {
    private func parse(_ body: Any, mainFrame: Bool = true) -> BridgeMessage? {
        BridgeMessage.parse(body, isMainFrame: mainFrame)
    }

    private func stamped(_ type: String, line: Any) -> [String: Any] {
        ["type": type, "line": line, "rev": 4, "note": "A/B.md"]
    }

    @Test func messagesFromSubframesAreDropped() {
        #expect(parse(["type": "ready"], mainFrame: false) == nil)
        #expect(parse(stamped("toggleTask", line: 3), mainFrame: false) == nil)
        #expect(parse(["type": "openURL", "url": "https://example.com/"], mainFrame: false) == nil)
    }

    @Test func malformedBodiesAreDropped() {
        #expect(parse("ready") == nil)
        #expect(parse(["type": 5]) == nil)
        #expect(parse(["type": "unknown"]) == nil)
        #expect(parse([String: Any]()) == nil)
        #expect(parse(NSNull()) == nil)
    }

    /// A tapped tag of the text: one word, as the index takes it, and nothing a forged page could stretch.
    @Test func openTagCarriesOneName() {
        func name(_ value: Any) -> String? {
            if case .openTag(let name)? = parse(["type": "openTag", "name": value]) { return name }
            return nil
        }
        #expect(name("Area/Sub") == "Area/Sub")
        #expect(name("čaj") == "čaj")
        #expect(name("") == nil)
        #expect(name("two words") == nil)
        #expect(name("line\nbreak") == nil)
        #expect(name(5) == nil)
        #expect(name(String(repeating: "a", count: BridgeMessage.maxWordLength + 1)) == nil)
        #expect(parse(["type": "openTag", "name": "kolo"], mainFrame: false) == nil)
    }

    @Test func lineNumbersAreWholeNonNegativeNumbers() {
        func line(_ value: Any) -> Int? {
            if case .toggleTask(let line, _)? = parse(stamped("toggleTask", line: value)) { return line }
            return nil
        }
        #expect(line(0) == 0)
        #expect(line(41) == 41)
        #expect(line(NSNumber(value: 7.0)) == 7)
        #expect(line(-1) == nil)
        #expect(line(2.5) == nil)
        #expect(line(Double.nan) == nil)
        #expect(line(Double.infinity) == nil)
        #expect(line(true) == nil)  // a boolean is an NSNumber too
        #expect(line("3") == nil)
        #expect(line(NSNull()) == nil)
        #expect(line(BridgeMessage.maxLine) == BridgeMessage.maxLine)
        #expect(line(BridgeMessage.maxLine + 1) == nil)
        #expect(line(1e300) == nil)
        #expect(parse(["type": "toggleTask", "line": 1]) == nil)  // no revision, no note
        #expect(parse(["type": "editAt", "line": 1, "rev": -1, "note": "a.md"]) == nil)
        #expect(parse(["type": "editAt", "line": 1, "rev": 1, "note": 5]) == nil)
        #expect(parse(["type": "editLine", "line": 1, "rev": 1, "note": "a.md"]) == nil)  // no longer a message
    }

    @Test func lineBoundMessagesCarryTheirDocumentStamp() throws {
        guard case .editAt(let point, let stamp)? = parse(stamped("editAt", line: 9)) else {
            Issue.record("editAt expected")
            return
        }
        #expect(point == PreviewEditPoint(line: 9))
        #expect(stamp == DocumentStamp(revision: 4, note: "A/B.md"))
    }

    @Test func anEditSpotCarriesTheWordUnderThePointerOrNone() {
        func point(_ extra: [String: Any]) -> PreviewEditPoint? {
            var body: [String: Any] = ["type": "editAt", "line": 3, "rev": 1, "note": "a.md"]
            body.merge(extra) { _, new in new }
            if case .editAt(let point, _)? = parse(body) { return point }
            return nil
        }
        #expect(
            point(["word": "slovo", "occurrence": 1, "offset": 2])
                == PreviewEditPoint(line: 3, word: "slovo", occurrence: 1, offset: 2))
        #expect(point(["word": NSNull()]) == PreviewEditPoint(line: 3))
        #expect(point(["word": "slovo"]) == nil)  // which of the words, and where in it, is missing
        #expect(point(["word": "slovo", "occurrence": 0, "offset": 9]) == nil)  // beyond the word
        #expect(point(["word": "", "occurrence": 0, "offset": 0]) == nil)
        #expect(point(["word": String(repeating: "a", count: 201), "occurrence": 0, "offset": 0]) == nil)
        #expect(point(["word": 5, "occurrence": 0, "offset": 0]) == nil)
        #expect(point(["word": "a", "occurrence": -1, "offset": 0]) == nil)
    }

    @Test func anEditSpotCarriesThePositionInTheSourceWholeOrNotAtAll() {
        func point(_ extra: [String: Any]) -> PreviewEditPoint?? {
            var body: [String: Any] = ["type": "editAt", "line": 3, "rev": 1, "note": "a.md"]
            body.merge(extra) { _, new in new }
            guard case .editAt(let point, _)? = parse(body) else { return .none }
            return .some(point)
        }
        #expect(
            point(["sourceLine": 3, "sourceColumn": 7])
                == .some(PreviewEditPoint(line: 3, source: PreviewSourcePosition(line: 3, column: 7))))
        #expect(point([:]) == .some(PreviewEditPoint(line: 3)))
        #expect(point(["sourceLine": 3]) == .none)
        #expect(point(["sourceColumn": 3]) == .none)
        #expect(point(["sourceLine": -1, "sourceColumn": 0]) == .none)
        #expect(point(["sourceLine": 1, "sourceColumn": -1]) == .none)
        #expect(point(["sourceLine": 1, "sourceColumn": BridgeMessage.maxLine + 1]) == .none)
        // a long line of an ordinary paragraph is a valid column
        #expect(point(["sourceLine": 1, "sourceColumn": 18_000]) != .none)
        #expect(point(["sourceLine": "1", "sourceColumn": 0]) == .none)
    }

    @Test func aSelectionIsARangeOfLinesOrNone() {
        func lines(_ start: Any?, _ end: Any?) -> ClosedRange<Int>?? {
            var body: [String: Any] = ["type": "selection", "rev": 2, "note": "a.md"]
            if let start { body["start"] = start }
            if let end { body["end"] = end }
            guard case .selection(let lines, _)? = parse(body) else { return .none }
            return .some(lines)
        }
        #expect(lines(3, 7) == .some(3...7))
        #expect(lines(4, 4) == .some(4...4))
        #expect(lines(NSNull(), NSNull()) == .some(nil))
        #expect(lines(nil, nil) == .some(nil))
        #expect(lines(7, 3) == nil)  // it ends before it starts
        #expect(lines(3, NSNull()) == nil)
        #expect(lines(NSNull(), 3) == nil)
        #expect(lines(-1, 3) == nil)
        #expect(lines("3", 4) == nil)
        #expect(lines(0, BridgeMessage.maxLine + 1) == nil)
    }

    @Test func onlyWebAndMailLinksOpen() {
        func opened(_ text: String) -> URL? {
            if case .openURL(let url)? = parse(["type": "openURL", "url": text]) { return url }
            return nil
        }
        #expect(opened("https://example.com/a?b=1#c") != nil)
        #expect(opened("http://example.com") != nil)
        #expect(opened("HTTPS://example.com") != nil)
        #expect(opened("mailto:jan@example.com") != nil)
        for forbidden in [
            "file:///etc/hosts", "javascript:alert(1)", "note62://vault/a.md", "data:text/html,x", "tel:123",
            "x-apple-systempreferences:",
            "ftp://example.com/", "https://", "http:///path", "", "not a url", "https://exa\nmple.com/",
            "https://" + String(repeating: "a", count: BridgeMessage.maxURLLength),
        ] {
            #expect(opened(forbidden) == nil, "\(forbidden.prefix(40))")
        }
        #expect(parse(["type": "openURL", "url": 5]) == nil)
        #expect(parse(["type": "openURL"]) == nil)
    }

    @Test func theSourceLinkOfATaskCarriesItsLine() {
        let message = parse(["type": "openNoteAtLine", "path": "A/B.md", "line": 7])
        guard case .openNoteAtLine(let path, let line)? = message else {
            Issue.record("the message was dropped")
            return
        }
        #expect(path == "A/B.md" && line == 7)
        #expect(parse(["type": "openNoteAtLine", "path": "../B.md", "line": 7]) == nil)
        #expect(parse(["type": "openNoteAtLine", "path": "B.md", "line": -1]) == nil)
        #expect(parse(["type": "openNoteAtLine", "line": 1]) == nil)
    }

    @Test func aTappedPictureIsAPathOfTheVault() {
        let tapped = parse(["type": "openImage", "path": "a/b.sketch.png", "occurrence": 2])
        guard case .openImage(let path, let occurrence)? = tapped else {
            Issue.record("not a tapped picture")
            return
        }
        #expect(path == "a/b.sketch.png" && occurrence == 2)
        // Without a place in the note (a picture of an embedded note), or with a wrong one.
        for extra: [String: Any] in [[:], ["occurrence": -1]] {
            let message = parse(["type": "openImage", "path": "b.png"].merging(extra) { $1 })
            guard case .openImage(_, nil)? = message else {
                Issue.record("not a picture without a place")
                return
            }
        }
        #expect(parse(["type": "openImage", "path": "../b.png"]) == nil)
        #expect(parse(["type": "openImage"]) == nil)
    }

    @Test func notePathsStayInsideTheVault() {
        /// nil: the message was dropped; otherwise the path it carries (which may be nil: unresolved link)
        func path(_ value: Any?) -> (accepted: Bool, path: String?) {
            var body: [String: Any] = ["type": "openNote", "target": "T", "fragment": ""]
            if let value { body["path"] = value }
            guard case .openNote(let path, _, _)? = parse(body) else { return (false, nil) }
            return (true, path)
        }
        #expect(path("Projects/Kolo/Plan.md").path == "Projects/Kolo/Plan.md")
        #expect(path("a b/č.md").path == "a b/č.md")
        #expect(path(NSNull()).accepted && path(NSNull()).path == nil)  // unresolved link: the host decides what to do
        #expect(path(nil).accepted && path(nil).path == nil)
        for bad in [
            "../x.md", "a/../../x.md", "/etc/hosts", "a/./b", "a//b", "a\\b", "a/b/", "", "a\u{0}b", "a\nb", ".",
        ] {
            #expect(!path(bad).accepted, "\(bad.debugDescription)")
        }
        #expect(!path(5).accepted)
        #expect(!path(String(repeating: "a", count: BridgeMessage.maxPathLength + 1)).accepted)
    }

    @Test func linkTextsAreBounded() {
        let long = String(repeating: "x", count: BridgeMessage.maxTextLength + 1)
        #expect(parse(["type": "openNote", "target": long, "fragment": ""]) == nil)
        #expect(parse(["type": "openNote", "target": "T", "fragment": long]) == nil)
        #expect(parse(["type": "openNote", "target": 5, "fragment": ""]) == nil)
        #expect(parse(["type": "openNote", "target": "T"]) != nil)  // the fragment is optional
        #expect(parse(["type": "openNote", "target": "a\u{0}b", "fragment": ""]) == nil)
    }

    @Test func scrollPositionsAreFiniteAndBounded() {
        func line(_ value: Any) -> Double? {
            if case .scrolled(let line)? = parse(["type": "scrolled", "line": value]) { return line }
            return nil
        }
        #expect(line(0) == 0)
        #expect(line(12.5) == 12.5)
        #expect(line(-1) == nil)
        #expect(line(Double.nan) == nil)
        #expect(line(1e12) == nil)
        #expect(line("1") == nil)
        #expect(line(false) == nil)
    }

    @Test func consoleMessages() {
        if case .console(let text)? = parse(["type": "console", "text": String(repeating: "e", count: 5000)]) {
            #expect(text.count == BridgeMessage.maxConsoleLength)
        } else {
            Issue.record("console expected")
        }
    }

    @Test func toggleOfATaskInAViewIsValidated() {
        func message(_ path: Any, line: Any = 4, source: Any = "- [ ] a") -> [String: Any] {
            ["type": "toggleViewTask", "path": path, "line": line, "source": source, "rev": 1, "note": "N.md"]
        }
        guard case .toggleViewTask(let path, let line, let source, let stamp)? = parse(message("A/B.md")) else {
            Issue.record("a valid message is accepted")
            return
        }
        #expect(
            path == "A/B.md" && line == 4 && source == "- [ ] a" && stamp == DocumentStamp(revision: 1, note: "N.md"))
        #expect(parse(message("../B.md")) == nil)
        #expect(parse(message("/etc/hosts")) == nil)
        #expect(parse(message(5)) == nil)
        #expect(parse(message("A.md", line: -1)) == nil)
        #expect(parse(message("A.md", source: 5)) == nil)
        #expect(parse(message("A.md"), mainFrame: false) == nil)
        #expect(parse(["type": "toggleViewTask", "path": "A.md", "line": 1, "source": ""]) == nil)  // no stamp
    }

    @Test func openingAViewBlockIsValidated() {
        func message(_ key: Any) -> [String: Any] { ["type": "openViewBlock", "key": key, "rev": 2, "note": "N.md"] }
        guard case .openViewBlock(let key, let stamp)? = parse(message("type: table")) else {
            Issue.record("a valid message is accepted")
            return
        }
        #expect(key == "type: table" && stamp == DocumentStamp(revision: 2, note: "N.md"))
        #expect(parse(message(5)) == nil)
        #expect(parse(message(String(repeating: "k", count: BridgeMessage.maxSourceLength + 1))) == nil)
        #expect(parse(message("a\u{0}b")) == nil)
        #expect(parse(message("type: table"), mainFrame: false) == nil)
        #expect(parse(["type": "openViewBlock", "key": "type: table"]) == nil)  // no stamp
    }

    @Test func blockKeysIgnoreIndentationBlankLinesAndLineEndings() {
        #expect(PreviewTaskView.key(forBlock: "view: today\n") == "view: today")
        #expect(PreviewTaskView.key(forBlock: "  view: tag \r\n\r\n tag: x\r") == "view: tag\ntag: x")
        #expect(PreviewTaskView.key(forBlock: "") == "")
    }
}
