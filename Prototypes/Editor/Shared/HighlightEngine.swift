import Foundation
import os
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Incremental highlighter over NSTextStorage. Keeps line starts and the block state at the start of every line.
/// After an edit only the touched lines are re-tokenized, until the block state converges with the stored one.
/// On open, the first screens are highlighted synchronously and the rest in time-boxed slices on the main queue.
#if canImport(AppKit)
typealias EditActions = NSTextStorageEditActions
#else
typealias EditActions = NSTextStorage.EditActions
#endif

final class HighlightEngine: NSObject, NSTextStorageDelegate {
    let storage: NSTextStorage
    private(set) var starts: [Int] = [0]
    private var states: [BlockState] = [.docStart]
    /// Lines `< highlighted` are highlighted and their states are valid.
    private(set) var highlighted = 0
    private var buf = [UInt16](repeating: 0, count: 4096)
    private var spans: [Span] = []
    private var suppress = false
    private var slicePending = false
    var onFullyHighlighted: (() -> Void)?

    // Measurements
    private let signposter = OSSignposter(subsystem: "com.note62.proto", category: "editor")
    var lastEditMicros: Double = 0
    var lastEditLines = 0
    var editMicros: [Double] = []

    init(storage: NSTextStorage) {
        self.storage = storage
        super.init()
        storage.delegate = self
    }

    var lineCount: Int { starts.count }
    var isComplete: Bool { highlighted >= lineCount }

    // MARK: Loading

    /// Replaces the whole text without highlighting it incrementally; highlights the head, schedules the rest.
    func load(_ text: String, initialLines: Int = 120) {
        suppress = true
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        suppress = false
        storage.setAttributes(Theme.base, range: NSRange(location: 0, length: storage.length))
        rebuildLines()
        highlighted = 0
        process(from: 0, regionEnd: 0, limit: min(initialLines, lineCount), batch: true)
        highlighted = min(initialLines, lineCount)
        scheduleSlice()
    }

    /// Highlights everything synchronously (for tests and the benchmark baseline).
    func highlightAllNow() {
        let from = highlighted
        process(from: from, regionEnd: 0, limit: lineCount, batch: true)
        highlighted = lineCount
    }

    func reHighlightAll() {
        for i in 1..<max(1, states.count) { states[i] = .normal }
        process(from: 0, regionEnd: 0, limit: lineCount, batch: true)
        highlighted = lineCount
    }

    private func rebuildLines() {
        let len = storage.length
        let ns = storage.string as NSString
        var all = [UInt16](repeating: 0, count: len)
        ns.getCharacters(&all, range: NSRange(location: 0, length: len))
        var s = [0]
        s.reserveCapacity(len / 40)
        for i in 0..<len where all[i] == 10 { s.append(i + 1) }
        starts = s
        states = [BlockState](repeating: .normal, count: s.count)
        states[0] = .docStart
    }

    private func scheduleSlice() {
        guard !slicePending, highlighted < lineCount else {
            if highlighted >= lineCount { onFullyHighlighted?() }
            return
        }
        slicePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.slicePending = false
            let deadline = DispatchTime.now() + .milliseconds(6)
            var l = self.highlighted
            self.storage.beginEditing()
            while l < self.lineCount, DispatchTime.now() < deadline {
                let end = min(self.lineCount, l + 200)
                self.process(from: l, regionEnd: 0, limit: end, batch: false)
                l = end
            }
            self.highlighted = l
            self.storage.endEditing()
            self.scheduleSlice()
        }
    }

    // MARK: Editing

    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: EditActions, range er: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), !suppress else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let state = signposter.beginInterval("highlight-edit")
        let oldLen = er.length - delta
        let oldTotal = ts.length - delta
        let a = lineIndex(containing: er.location)
        let b = lineIndex(containing: er.location + oldLen)
        let oldRegionEnd = b + 1 < starts.count ? starts[b + 1] : oldTotal
        let newRegionEnd = oldRegionEnd + delta
        let newRegionStart = starts[a]
        // line starts inside the new region
        let regionLen = newRegionEnd - newRegionStart
        var local = [UInt16](repeating: 0, count: regionLen)
        (ts.string as NSString).getCharacters(&local, range: NSRange(location: newRegionStart, length: regionLen))
        var newStarts = [newRegionStart]
        let total = ts.length
        for i in 0..<regionLen where local[i] == 10 {
            let p = newRegionStart + i + 1
            // the EOF entry (empty last line) belongs to the region only if the replaced lines included the final line
            if p < newRegionEnd || (p == newRegionEnd && newRegionEnd == total && b + 1 == starts.count) { newStarts.append(p) }
        }
        let k = newStarts.count
        starts.replaceSubrange(a...b, with: newStarts)
        if delta != 0 { for j in (a + k)..<starts.count { starts[j] += delta } }
        states.replaceSubrange(a...b, with: [BlockState](repeating: states[a], count: k))
        if a >= highlighted {
            // not yet highlighted region: the slice loop will get to it
        } else {
            if b >= highlighted { highlighted = a + k } else { highlighted += k - (b - a + 1) }
            let reached = process(from: a, regionEnd: newRegionEnd, limit: highlighted, batch: false)
            lastEditLines = reached - a
        }
        let dt = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000
        lastEditMicros = dt
        editMicros.append(dt)
        signposter.endInterval("highlight-edit", state)
    }

    /// Block state at the start of the line containing `pos` (only `.normal`/`.docStart` allow list continuation).
    func blockState(at pos: Int) -> BlockState {
        var l = lineIndex(containing: pos)
        if l >= highlighted { highlightAllNow(); l = lineIndex(containing: pos) }
        return states[l]
    }

    /// Consistency check used by the self-tests: line starts equal a full rescan.
    func lineStartsAreConsistent() -> Bool {
        let ns = storage.string as NSString
        var expected = [0]
        for i in 0..<ns.length where ns.character(at: i) == 10 { expected.append(i + 1) }
        return expected == starts
    }

    /// Binary search: the line whose start is <= pos.
    func lineIndex(containing pos: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= pos { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func lineRange(containing pos: Int) -> NSRange {
        let i = lineIndex(containing: pos)
        let e = i + 1 < starts.count ? starts[i + 1] : storage.length
        return NSRange(location: starts[i], length: e - starts[i])
    }

    // MARK: Core

    /// Highlights lines from `from` while `< limit`; stops early when the state converges beyond `regionEnd`.
    /// Returns the index of the first line not processed.
    @discardableResult
    private func process(from: Int, regionEnd: Int, limit: Int, batch: Bool) -> Int {
        if batch { storage.beginEditing() }
        defer { if batch { storage.endEditing() } }
        let ns = storage.string as NSString
        let total = storage.length
        var l = from
        let count = starts.count
        while l < limit, l < count {
            let s = starts[l]
            var e = l + 1 < count ? starts[l + 1] : total
            let full = NSRange(location: s, length: e - s)
            while e > s, true {
                // trim line terminator
                let c = ns.character(at: e - 1)
                if c == 10 || c == 13 { e -= 1 } else { break }
            }
            let len = e - s
            if buf.count < len { buf = [UInt16](repeating: 0, count: len * 2) }
            if len > 0 { ns.getCharacters(&buf, range: NSRange(location: s, length: len)) }
            spans.removeAll(keepingCapacity: true)
            let next = buf.withUnsafeBufferPointer { Tokenizer.tokenize(UnsafeBufferPointer(rebasing: $0[0..<len]), state: states[l], spans: &spans) }
            apply(full, spans)
            l += 1
            if l < count {
                if starts[l] >= regionEnd, states[l] == next, regionEnd > 0 { break }
                states[l] = next
            }
        }
        return l
    }

    private func apply(_ line: NSRange, _ spans: [Span]) {
        storage.setAttributes(Theme.base, range: line)
        for sp in spans where sp.len > 0 {
            storage.addAttributes(Theme.attributes(for: sp.kind, arg: sp.arg), range: NSRange(location: line.location + sp.loc, length: sp.len))
        }
    }
}
