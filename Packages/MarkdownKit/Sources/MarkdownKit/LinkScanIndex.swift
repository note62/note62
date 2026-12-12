// Index arithmetic over scalar arrays reads best with short names.
// swiftlint:disable identifier_name

import Foundation

/// Answers "where does the destination or the title that starts here end" in constant time for a long line, so that
/// a line of many `[a](b` that are never closed is not scanned to its end once for each of them. Built once per line
/// (`LineMemo`) in linear time. Backslash escapes are read from the start of the line (the character after a `\`
/// is skipped), as the scans from a link do it for every position that can follow a `(`.
final class LinkScanIndex {
    private let n: Int
    /// The scalar after a backslash: it is part of the escape.
    private var skipped: [Bool]
    /// First position at or after `i` that is a space or a control character (not escaped), or `n`.
    private var runEnd: [Int32]
    /// Parentheses opened minus closed before `i` (escaped ones do not count).
    private var balance: [Int32]
    /// First index `q > i` with `balance[q] < balance[i]`, or `-1`.
    private var below: [Int32]
    private var closers: [UInt32: [Int32]] = [:]

    init(_ s: Scalars) {
        n = s.count
        skipped = [Bool](repeating: false, count: n + 1)
        var i = 0
        while i < n {
            if s[i] == "\\" {
                if i + 1 < n { skipped[i + 1] = true }
                i += 2
            } else {
                i += 1
            }
        }
        runEnd = [Int32](repeating: Int32(n), count: n + 1)
        balance = [Int32](repeating: 0, count: n + 1)
        for p in 0..<n {
            var delta: Int32 = 0
            if !skipped[p], s[p] != "\\" {
                if s[p] == "(" { delta = 1 } else if s[p] == ")" { delta = -1 }
            }
            balance[p + 1] = balance[p] + delta
        }
        for p in stride(from: n - 1, through: 0, by: -1) {
            let stops = !skipped[p] && (s[p].value <= 32 || s[p].value == 127)
            runEnd[p] = stops ? Int32(p) : runEnd[p + 1]
        }
        below = [Int32](repeating: -1, count: n + 1)
        var stack: [Int] = []
        for q in 0...n {
            while let top = stack.last, balance[q] < balance[top] {
                below[top] = Int32(q)
                stack.removeLast()
            }
            stack.append(q)
        }
        tick(4 * n)
    }

    /// The end of the plain destination that starts at `start`, as `plainDestination` finds it.
    func plainDestinationEnd(_ s: Scalars, _ start: Int) -> Int? {
        guard start <= n else { return nil }
        let stop = Int(runEnd[start])
        let q = Int(below[start])
        // A `)` that has no `(` in front of it ends the destination.
        if q >= 0, q - 1 < stop { return q - 1 }
        return balance[stop] == balance[start] ? stop : nil
    }

    /// The first unescaped `close` at or after `from`, or nil.
    func next(_ s: Scalars, _ close: Unicode.Scalar, from: Int) -> Int? {
        if closers[close.value] == nil {
            var positions = [Int32](repeating: -1, count: n + 2)
            for p in stride(from: n - 1, through: 0, by: -1) {
                positions[p] = !skipped[p] && s[p] == close && s[p] != "\\" ? Int32(p) : positions[p + 1]
            }
            closers[close.value] = positions
            tick(n)
        }
        guard let positions = closers[close.value], from >= 0, from < positions.count, positions[from] >= 0 else {
            return nil
        }
        return Int(positions[from])
    }
}

// swiftlint:enable identifier_name
