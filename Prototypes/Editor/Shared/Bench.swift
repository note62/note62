import Foundation

/// What the benchmark needs from a platform editor.
protocol BenchHost: AnyObject {
    var engine: HighlightEngine { get }
    /// Sets the text and returns once the first screen is laid out and drawn.
    func benchLoad(_ text: String)
    /// Types `s` at `offset` like a user would (selection + insertText) and flushes layout + display.
    func benchType(_ s: String, at offset: Int)
    /// Deletes `length` characters before `offset` (backspace-like), flushes.
    func benchDelete(length: Int, before offset: Int)
    /// Scrolls to `fraction` (0...1) of the document and flushes layout + display.
    func benchScroll(to fraction: Double)
    var benchLength: Int { get }
    /// Layout + display of the unchanged view (harness overhead baseline).
    func benchFlush()
    var benchContentHeight: Double { get }
}

enum Bench {
    static func ms(_ f: () -> Void) -> Double {
        let t0 = DispatchTime.now().uptimeNanoseconds
        f()
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    static func stats(_ xs: [Double]) -> String {
        guard !xs.isEmpty else { return "n=0" }
        let s = xs.sorted()
        func p(_ q: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * q))] }
        return String(format: "n=%d p50=%.2f p95=%.2f p99=%.2f max=%.2f ms", s.count, p(0.5), p(0.95), p(0.99), s.last!)
    }

    @MainActor
    static func run(host: BenchHost, text: String, label: String, done: @escaping (String) -> Void) {
        var out: [String] = []
        let bytes = text.utf8.count
        out.append("== Editor benchmark (\(label)) ==")
        out.append("note: \(bytes) bytes, \((text as NSString).length) UTF-16 units")

        let open = ms { host.benchLoad(text) }
        out.append(String(format: "open (set text + highlight head + first layout + draw): %.1f ms", open))
        out.append("lines: \(host.engine.lineCount)")
        let h0 = host.benchContentHeight

        let t0 = DispatchTime.now().uptimeNanoseconds
        while !host.engine.isComplete { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002)) }
        let full = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        out.append(String(format: "background highlight of the rest (sliced, main queue, 6 ms slices): %.0f ms", full))

        // full synchronous highlight for reference
        let ref = ms { host.engine.highlightAllNowForReference() }
        out.append(String(format: "reference: synchronous re-highlight of the whole note: %.0f ms", ref))

        var base: [Double] = []
        for _ in 0..<50 { base.append(ms { host.benchFlush() }) }
        out.append("harness baseline: flush of an unchanged view: \(stats(base))")

        // typing
        let len = host.benchLength
        var perPos: [(String, Int)] = [("start", 200), ("middle", len / 2), ("end", len - 5)]
        var all: [Double] = []
        for (name, pos0) in perPos {
            var total: [Double] = []
            var engine: [Double] = []
            var pos = pos0
            host.engine.editMicros.removeAll()
            for i in 0..<100 {
                let ch = i % 17 == 16 ? " " : "a"
                total.append(ms { host.benchType(ch, at: pos) })
                pos += 1
            }
            engine = host.engine.editMicros.map { $0 / 1000 }
            all += total
            out.append("typing @\(name): total   \(stats(total))")
            out.append("typing @\(name): highlight only \(stats(engine))")
            host.benchDelete(length: 100, before: pos)
        }
        perPos.removeAll()
        out.append("typing overall: \(stats(all))")

        // worst case: opening a code fence in the middle changes the block state of everything below
        let mid = host.benchLength / 2
        host.engine.editMicros.removeAll()
        var fence = ms { host.benchType("\n```\n", at: mid) }
        let eng1 = host.engine.editMicros.last ?? 0
        let lines1 = host.engine.lastEditLines
        out.append(String(format: "worst case: typing a ``` line mid-note: total %.1f ms, highlight %.1f ms, lines re-tokenized %d", fence, eng1 / 1000, lines1))
        fence = ms { host.benchDelete(length: 5, before: mid + 5) }
        out.append(String(format: "worst case: removing it again: total %.1f ms, highlight %.1f ms, lines re-tokenized %d", fence, (host.engine.editMicros.last ?? 0) / 1000, host.engine.lastEditLines))

        // scrolling
        var steps: [Double] = []
        for i in 0...300 { steps.append(ms { host.benchScroll(to: Double(i) / 300) }) }
        out.append("scroll sweep 0 -> 100 % in 300 steps (layout + draw per step): \(stats(steps))")
        let h1 = host.benchContentHeight
        out.append(String(format: "content height: estimated at open %.0f pt, after the full scroll sweep %.0f pt (%+.1f %%) - this is the scrollbar/scroll-position jump", h0, h1, (h1 - h0) / h0 * 100))
        var jumps: [Double] = []
        var seed: UInt64 = 42
        for _ in 0..<40 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let f = Double(seed >> 33) / Double(1 << 31)
            jumps.append(ms { host.benchScroll(to: f) })
        }
        out.append("random jumps (cold viewport): \(stats(jumps))")
        let report = out.joined(separator: "\n")
        done(report)
    }
}

extension HighlightEngine {
    func highlightAllNowForReference() {
        reHighlightAll()
    }
}
