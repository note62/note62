import Foundation
import Testing

@testable import MarkdownKit

/// About 1 MB (20 000 lines) of a realistic mix: headings, paragraphs with inline elements, lists, tasks, quotes,
/// callouts, tables, code blocks and comments.
private func megabyteNote() -> String {
    let block = """
        ## Sekce o servisu kola

        Odstavec s **tučným**, *kurzívou*, `kódem`, [[Servis kola|odkazem]] a [webem](https://example.com/a_b?x=1) a #tag @2026-12-11.
        Druhý řádek odstavce s ==zvýrazněním==, ~~škrtem~~ a emoji 🚲 a diakritikou: žluťoučký kůň. ^blok

        - [ ] Zavolat do servisu @2026-12-11 09:30 !! #kolo
        - [x] Odeslat fakturu @2026-12-10 done:2026-12-10
            - [ ] Podúkol s [[Poznámka#Nadpis]]
        - Položka seznamu s `kódem`

        > [!warning] Pozor
        > Text calloutu s **tučným** a #tagem.

        | Fáze | Obsah | Kdo |
        | ---- | ----- | --- |
        | 1    | MVP   | Mac |
        | 2    | Sync  | iOS |

        ```swift
        let x = "#neniTag a [[neniOdkaz]]"
        ```

        %% skrytý komentář %%

        Poslední řádek bloku s [badge]{.badge .green} a https://example.com/path#sekce.

        """
    var text = ""
    while text.utf16.count < 1_000_000 { text += block }
    return text
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

@Test func benchmarkOneMegabyte() {
    let text = megabyteNote()
    let clock = ContinuousClock()
    var tokenizer = MarkdownTokenizer("")
    let full = clock.measure { tokenizer = MarkdownTokenizer(text) }
    let tokenCount = tokenizer.tokens.count

    // One typed character in the middle of the document (the context does not change).
    var edits: [Double] = []
    var offset = text.utf16.count / 2
    for _ in 0..<50 {
        edits.append(milliseconds(clock.measure { tokenizer.replace(offset..<offset, with: "x") }))
        offset += 1
    }
    edits.sort()
    // Opening a code fence that is closed in the next block: the context settles quickly.
    let local = clock.measure { tokenizer.replace(0..<0, with: "```\n") }
    tokenizer.replace(0..<4, with: "")
    // A fence of four backticks is never closed: the context changes up to the end of the document.
    let whole = clock.measure { tokenizer.replace(0..<0, with: "````\n") }
    tokenizer.replace(0..<5, with: "")
    var restUpdate = tokenizer.replace(0..<0, with: "", budget: 0)
    let budgeted = clock.measure { restUpdate = tokenizer.replace(0..<0, with: "````\n", budget: 100) }
    let background = clock.measure { while tokenizer.continueRecompute(maxLines: 2000) != nil {} }

    print(
        """
        MarkdownKit benchmark: \(text.utf16.count) UTF-16 units, \(tokenCount) tokens
          full pass:             \(milliseconds(full)) ms
          one character:         median \(edits[edits.count / 2]) ms, max \(edits.last ?? 0) ms
          fence closed nearby:   \(milliseconds(local)) ms
          fence closed nowhere:  \(milliseconds(whole)) ms (rest of the document scanned),
                                 \(milliseconds(budgeted)) ms with a budget of 100 lines, \(milliseconds(background)) ms for the rest
        """)
    #expect(!restUpdate.isComplete)
    #expect(tokenCount > 100_000)
    #if !DEBUG
    // docs/03: opening a 1 MB note in 200 ms, smooth typing.
    #expect(milliseconds(full) < 200)
    #expect(edits[edits.count / 2] < 8)
    #endif
}
