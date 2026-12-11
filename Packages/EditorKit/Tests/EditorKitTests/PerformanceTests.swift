import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

/// About 1 MB (20 000+ lines) of a realistic mix, the same as the benchmark of `MarkdownKit` and of the
/// prototype P1 (`Prototypes/Editor/Shared/Bench.swift`: a note of 1 MB, typing at the start, in the middle and
/// at the end, a fence typed in the middle).
func megabyteNote() -> String {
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

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
}

/// The limits are for a debug build on a CI machine (`swift test`), several times slower than release; the
/// numbers measured in release are in the PR. They catch an accidental full pass per keystroke (hundreds of
/// milliseconds), not small changes.
@Suite struct LatencyTests {
    @Test func typingInAOneMegabyteNote() {
        let text = megabyteNote()
        let clock = ContinuousClock()
        var model = SyntaxModel("")
        let open = clock.measure { model = SyntaxModel(text) }
        var length = model.length
        var results: [String: [Double]] = [:]
        for (name, start) in [("start", 200), ("middle", length / 2), ("end", length - 5)] {
            var offset = start
            var times: [Double] = []
            for index in 0..<100 {
                let character = index % 17 == 16 ? " " : "a"
                times.append(
                    milliseconds(
                        clock.measure {
                            let update = model.replace(offset..<offset, with: character, budget: 300)
                            let runs = StylePlanner.runs(for: update.tokens, in: update.range)
                            #expect(update.range.upperBound > update.range.lowerBound || runs.isEmpty)
                        }))
                offset += 1
            }
            length += 100
            results[name] = times
        }
        print("EditorKit latency: open (tokenize 1 MB) \(milliseconds(open)) ms")
        for (name, times) in results.sorted(by: { $0.key < $1.key }) {
            print(
                "  typing @\(name): p50 \(percentile(times, 0.5)) ms, p95 \(percentile(times, 0.95)) ms, max \(times.max() ?? 0) ms"
            )
            #expect(percentile(times, 0.5) < 100 && percentile(times, 0.95) < 300, "typing @\(name) is slow")
        }
        #expect(milliseconds(open) < 5000)
    }

    @Test func aFenceTypedInTheMiddleDoesNotStallTheKeystroke() {
        var model = SyntaxModel(megabyteNote())
        let middle = model.length / 2
        let clock = ContinuousClock()
        // An unclosed four-backtick fence changes the context of everything below it. With a line budget the
        // edit returns early and the rest is scanned in slices.
        var update: MarkdownTokenizer.Update?
        let first = clock.measure { update = model.replace(middle..<middle, with: "\n````\n", budget: 300) }
        #expect(milliseconds(first) < 2000)
        #expect(update?.isComplete == false)
        var slices = 0
        var total = Duration.zero
        while model.needsRecompute {
            var slice: MarkdownTokenizer.Update?
            let time = clock.measure { slice = model.continueRecompute(maxLines: 1000) }
            total += time
            slices += 1
            #expect(milliseconds(time) < 2000)
            if slice == nil { break }
        }
        print("EditorKit fence in the middle: \(slices) slices, \(milliseconds(total)) ms in all")
        #expect(slices > 1)
        #expect(!model.needsRecompute)
    }

    @Test func hangingIndentsAndRunsOfTheWholeNoteAreFast() {
        let model = SyntaxModel(megabyteNote())
        let clock = ContinuousClock()
        let tokens = model.tokens
        let runs = clock.measure { _ = StylePlanner.runs(for: tokens, in: 0..<model.length) }
        print("EditorKit plan runs of the whole 1 MB note: \(milliseconds(runs)) ms (\(tokens.count) tokens)")
        #expect(milliseconds(runs) < 10_000)
    }
}
