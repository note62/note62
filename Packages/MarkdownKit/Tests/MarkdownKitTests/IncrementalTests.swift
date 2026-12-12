import Testing

@testable import MarkdownKit

private func check(_ tokenizer: MarkdownTokenizer, equals text: String, _ context: @autoclosure () -> String) {
    let fresh = MarkdownTokenizer(text)
    #expect(tokenizer.text == text, "\(context())")
    #expect(tokenizer.tokens == fresh.tokens, "\(context())")
}

@Test func editsGiveTheTokensOfAFullPass() {
    var rng = SplitMix64(state: 17)
    for document in 0..<150 {
        var text = randomText(&rng, count: Int.random(in: 0...40, using: &rng))
        var tokenizer = MarkdownTokenizer(text)
        var mirror = TokenMirror(tokenizer)
        for step in 0..<40 {
            let edit = randomEdit(in: text, &rng)
            let update = tokenizer.replace(edit.range, with: edit.replacement)
            mirror.apply(edit: edit.range, replacementLength: edit.replacement.utf16.count, update)
            #expect(mirror.tokens == Set(tokenizer.tokens), "document \(document) step \(step): mirror")
            text = applying(edit, to: text)
            check(
                tokenizer, equals: text, "document \(document) step \(step) edit \(edit) text \(text.debugDescription)")
            // The returned tokens are exactly the ones of the returned range.
            let inRange = tokenizer.tokens.filter {
                $0.range.lowerBound >= update.range.lowerBound && $0.range.upperBound <= update.range.upperBound
            }
            #expect(update.tokens == inRange, "document \(document) step \(step)")
            #expect(update.range.upperBound <= text.utf16.count)
            // The edit itself is inside the recomputed range.
            #expect(update.range.lowerBound <= edit.range.lowerBound)
            #expect(
                update.range.upperBound >= edit.range.lowerBound + edit.replacement.utf16.count || update.range.isEmpty)
        }
    }
}

@Test func editsWithABudgetFinishWithContinueRecompute() {
    var rng = SplitMix64(state: 99)
    for document in 0..<80 {
        var text = randomText(&rng, count: Int.random(in: 5...60, using: &rng))
        var tokenizer = MarkdownTokenizer(text)
        var mirror = TokenMirror(tokenizer)
        for step in 0..<30 {
            let edit = randomEdit(in: text, &rng)
            var update = tokenizer.replace(
                edit.range, with: edit.replacement, budget: Int.random(in: 0...3, using: &rng))
            mirror.apply(edit: edit.range, replacementLength: edit.replacement.utf16.count, update)
            text = applying(edit, to: text)
            #expect(update.isComplete == !tokenizer.needsRecompute)
            var guardCount = 0
            while !update.isComplete {
                let chunk = Int.random(in: 1...4, using: &rng)
                guard let next = tokenizer.continueRecompute(maxLines: chunk) else { break }
                update = next
                mirror.apply(update)
                guardCount += 1
                #expect(guardCount < 1000)
            }
            #expect(!tokenizer.needsRecompute)
            check(tokenizer, equals: text, "document \(document) step \(step)")
            #expect(mirror.tokens == Set(tokenizer.tokens), "document \(document) step \(step): mirror")
            // Sometimes the next edit arrives while work is pending.
            if Bool.random(using: &rng), step % 5 == 0 {
                let again = randomEdit(in: text, &rng)
                let first = tokenizer.replace(again.range, with: again.replacement, budget: 0)
                mirror.apply(edit: again.range, replacementLength: again.replacement.utf16.count, first)
                text = applying(again, to: text)
                let second = tokenizer.replace(0..<0, with: "")
                mirror.apply(edit: 0..<0, replacementLength: 0, second)
                check(tokenizer, equals: text, "document \(document) step \(step) (pending)")
                #expect(mirror.tokens == Set(tokenizer.tokens), "document \(document) step \(step): mirror (pending)")
            }
        }
    }
}

@Test func openingAFenceReportsAChangedContext() {
    var tokenizer = MarkdownTokenizer("line one\nline two #a\nline three #b\n")
    let update = tokenizer.replace(0..<0, with: "```\n")
    #expect(update.contextChanged)
    #expect(update.isComplete)
    #expect(update.range == 0..<tokenizer.utf16Count)
    #expect(tokenizer.tokens.filter { $0.kind == .tag }.isEmpty)
    // Closing it again restores the tags.
    let closed = tokenizer.replace(0..<4, with: "")
    #expect(closed.contextChanged)
    #expect(tokenizer.tokens.filter { $0.kind == .tag }.count == 2)
}

@Test func anOrdinaryEditStaysLocal() {
    var text = ""
    for i in 0..<200 { text += "Line \(i) with **bold** and #tag\n" }
    var tokenizer = MarkdownTokenizer(text)
    let offset = NSStringLike(text: text).offset(ofLine: 100)
    let update = tokenizer.replace(offset..<offset, with: "x")
    #expect(!update.contextChanged)
    // The edited line and the one before it.
    #expect(update.range.count < 200)
    #expect(update.tokens.contains { $0.kind == .strong })
}

@Test func partialSurrogateEditsDoNotCrash() {
    // Cutting an emoji in the middle (as an `NSRange` can) must not trap; the offsets stay exact.
    var tokenizer = MarkdownTokenizer("a😀 #tag\nb😀 **x**\n")
    tokenizer.replace(2..<3, with: "")
    #expect(tokenizer.utf16Count == "a😀 #tag\nb😀 **x**\n".utf16.count - 1)
    _ = tokenizer.tokens
    tokenizer.replace(1..<2, with: "é")
    _ = tokenizer.tokens
    tokenizer.replace(0..<tokenizer.utf16Count, with: "")
    #expect(tokenizer.tokens.isEmpty)
    tokenizer.replace(0..<0, with: "# new\n")
    #expect(tokenizer.tokens.contains { $0.kind == .heading(level: 1) })
}

@Test func editsAtTheEndOfTheText() {
    var tokenizer = MarkdownTokenizer("- [ ] a")
    tokenizer.replace(7..<7, with: " #t")
    #expect(tokenizer.text == "- [ ] a #t")
    #expect(tokenizer.tokens.contains { $0.kind == .tag })
    // Out of range edits are clamped.
    tokenizer.replace(100..<200, with: "\n")
    #expect(tokenizer.text == "- [ ] a #t\n")
}

@Test func carriageReturnJoinsAndSplits() {
    var tokenizer = MarkdownTokenizer("a\r\n- [ ] b\r\n")
    tokenizer.replace(1..<2, with: "")  // "a\n- ..." (CRLF becomes LF)
    check(tokenizer, equals: "a\n- [ ] b\r\n", "cr removed")
    tokenizer.replace(1..<1, with: "\r")  // "a\r\n"
    check(tokenizer, equals: "a\r\n- [ ] b\r\n", "cr inserted")
    tokenizer.replace(2..<2, with: "x")  // splits CR LF
    check(tokenizer, equals: "a\rx\n- [ ] b\r\n", "split")
}

@Test func unclosedCommentIsFoundAfterAnEdit() {
    var tokenizer = MarkdownTokenizer("a #one\n\nb #two\n")
    tokenizer.replace(0..<0, with: "%% ")
    check(tokenizer, equals: "%% a #one\n\nb #two\n", "unclosed")
    #expect(tokenizer.tokens.filter { $0.kind == .tag }.count == 2)  // plain text, tags are tags
    tokenizer.replace(9..<9, with: " %%")
    check(tokenizer, equals: "%% a #one %%\n\nb #two\n", "closed")
    #expect(tokenizer.tokens.filter { $0.kind == .tag }.count == 1)
}

@Test func unclosedFrontmatterIsFoundAfterAnEdit() {
    var tokenizer = MarkdownTokenizer("# H\ntext\n")
    tokenizer.replace(0..<0, with: "---\n")
    check(tokenizer, equals: "---\n# H\ntext\n", "unclosed frontmatter")
    #expect(tokenizer.tokens.contains { $0.kind == .heading(level: 1) })
    tokenizer.replace(8..<8, with: "---\n")
    check(tokenizer, equals: "---\n# H\n---\ntext\n", "closed frontmatter")
    #expect(!tokenizer.tokens.contains { $0.kind == .heading(level: 1) })
}

@Test func tokensInRange() {
    let text = "# H\ntext #tag\n\n```\ncode\n```\n"
    let tokenizer = MarkdownTokenizer(text)
    let all = tokenizer.tokens
    #expect(tokenizer.tokens(in: 0..<text.utf16.count) == all)
    #expect(tokenizer.tokens(in: 4..<8).isEmpty)
    #expect(tokenizer.tokens(in: 9..<10).map(\.kind) == [.tag])
    #expect(tokenizer.tokens(in: 5..<5).isEmpty)
    #expect(tokenizer.tokens(in: 1000..<2000).isEmpty)
    for token in tokenizer.tokens(in: 9..<13) { #expect(token.range.upperBound > 9 && token.range.lowerBound < 13) }
}

// A tiny helper for the locality test.
private struct NSStringLike {
    let text: String
    func offset(ofLine line: Int) -> Int {
        var count = 0
        var seen = 0
        for unit in text.utf16 {
            if seen == line { return count }
            count += 1
            if unit == 0x0A { seen += 1 }
        }
        return count
    }
}

@Test func arbitraryUTF16EditsNeverCrash() {
    // Offsets that cut surrogate pairs and CRLF pairs: nothing may trap, the offsets stay within the text.
    var rng = SplitMix64(state: 3)
    let alphabet =
        Array("*_`~=|[]()!#@^%$<>\\-+.:{}/ \t\n\r0123456789aé😀\u{301}".utf16) + [0xD83D, 0xDE00, 0xDC00, 0xD800]
    for _ in 0..<300 {
        var units = (0..<Int.random(in: 0...80, using: &rng)).map { _ in alphabet.randomElement(using: &rng) ?? 32 }
        var tokenizer = MarkdownTokenizer(String(decoding: units, as: UTF16.self))
        units = Array(tokenizer.text.utf16)
        for _ in 0..<30 {
            let lower = Int.random(in: 0...units.count, using: &rng)
            let upper = min(units.count, lower + Int.random(in: 0...4, using: &rng))
            let piece = (0..<Int.random(in: 0...3, using: &rng)).map { _ in alphabet.randomElement(using: &rng) ?? 32 }
            tokenizer.replace(lower..<upper, with: String(decoding: piece, as: UTF16.self))
            units.replaceSubrange(lower..<upper, with: Array(String(decoding: piece, as: UTF16.self).utf16))
            for token in tokenizer.tokens {
                #expect(token.range.lowerBound >= 0 && token.range.upperBound <= tokenizer.utf16Count)
            }
        }
    }
}

@Test func pendingWorkIsReportedByTheNextEdit() {
    var tokenizer = MarkdownTokenizer("a\nb #one\nc #two\nd #three\n")
    var mirror = TokenMirror(tokenizer)
    let first = tokenizer.replace(0..<0, with: "```\n", budget: 0)
    mirror.apply(edit: 0..<0, replacementLength: 4, first)
    #expect(!first.isComplete)
    let second = tokenizer.replace(8..<8, with: "x")
    mirror.apply(edit: 8..<8, replacementLength: 1, second)
    #expect(second.isComplete)
    #expect(!tokenizer.needsRecompute)
    #expect(mirror.tokens == Set(tokenizer.tokens))
    #expect(!mirror.tokens.contains { $0.kind == .tag })
}

// MARK: Lines that wait for a link label

@Test func aDefinitionRepaintsOnlyTheLinesNextToItFirst() {
    let see = String(repeating: "see [a] and more\n", count: 10)
    let text = see + String(repeating: "plain line\n", count: 80) + see
    var tokenizer = MarkdownTokenizer(text)
    var mirror = TokenMirror(tokenizer)
    let at = see.utf16.count + 40 * "plain line\n".utf16.count
    let definition = "\n[a]: /u\n\n"
    let update = tokenizer.replace(at..<at, with: definition, budget: 3)
    mirror.apply(edit: at..<at, replacementLength: definition.utf16.count, update)
    // The lines at both ends of the note changed, but they are not what was asked for: the update stays next to
    // the edit, and the rest follows in ranges of its own.
    #expect(!update.isComplete)
    #expect(update.range.contains(at) && update.range.count < text.utf16.count / 2)
    var ranges: [Range<Int>] = []
    while let next = tokenizer.continueRecompute(maxLines: 4) {
        mirror.apply(next)
        ranges.append(next.range)
        #expect(next.range.count < text.utf16.count / 2)
        if next.isComplete { break }
    }
    #expect(ranges.count >= 2)
    #expect(!tokenizer.needsRecompute)
    let edited = String(text.prefix(at)) + definition + String(text.dropFirst(at))
    check(tokenizer, equals: edited, "after a definition")
    #expect(mirror.tokens == Set(tokenizer.tokens))
    #expect(tokenizer.tokens.filter { $0.kind == .linkReference }.count == 20)
}

@Test func editsWhileLinesAreStaleMoveThemWithTheText() {
    var rng = SplitMix64(state: 2026)
    let labels = ["[a]", "[b]", "[a][b]", "[b][]", "[Foo]", "![a]", "[a]: /u", "[b]: /v", "[foo]: /f", "[Foo]: /g"]
    func piece(_ rng: inout SplitMix64) -> String {
        Int.random(in: 0..<3, using: &rng) == 0
            ? pieces.randomElement(using: &rng) ?? "" : labels.randomElement(using: &rng) ?? ""
    }
    for document in 0..<120 {
        var text = ""
        for _ in 0..<Int.random(in: 10...40, using: &rng) {
            text += piece(&rng) + (Bool.random(using: &rng) ? "\n" : " ")
        }
        var tokenizer = MarkdownTokenizer(text)
        var mirror = TokenMirror(tokenizer)
        for step in 0..<40 {
            var edit = randomEdit(in: text, &rng)
            edit.replacement =
                Int.random(in: 0..<3, using: &rng) == 0 ? "" : piece(&rng) + (Bool.random(using: &rng) ? "\n" : "")
            let update = tokenizer.replace(
                edit.range, with: edit.replacement, budget: Int.random(in: 0...3, using: &rng))
            mirror.apply(edit: edit.range, replacementLength: edit.replacement.utf16.count, update)
            text = applying(edit, to: text)
            // The tokens that the editor holds are always those of the tokenizer, finished or not.
            #expect(mirror.tokens == Set(tokenizer.tokens), "document \(document) step \(step): mirror")
            #expect(update.range.upperBound <= text.utf16.count)
            if step % 6 == 5 || Bool.random(using: &rng) && tokenizer.needsRecompute && step % 3 == 0 {
                var guardCount = 0
                while let next = tokenizer.continueRecompute(maxLines: Int.random(in: 1...3, using: &rng)) {
                    mirror.apply(next)
                    guardCount += 1
                    #expect(guardCount < 1000)
                }
                #expect(!tokenizer.needsRecompute)
                check(tokenizer, equals: text, "document \(document) step \(step) finished")
                #expect(mirror.tokens == Set(tokenizer.tokens), "document \(document) step \(step): mirror finished")
            }
        }
        while let next = tokenizer.continueRecompute(maxLines: nil) { mirror.apply(next) }
        check(tokenizer, equals: text, "document \(document) end")
    }
}
