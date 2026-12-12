import Testing

@testable import MarkdownKit

@Test func moduleName() {
    #expect(MarkdownKitModule.name == "MarkdownKit")
}

// MARK: UTF-16 conversion and scalar offsets (#222)

@Test func utf16UnitsEqualTheUTF16View() {
    let samples = [
        "", "a", "ahoj světe", "žluťoučký kůň", "🚲 a 𝄞 a 日本語", "e\u{301} ZWJ 👨‍👩‍👧", "\u{FEFF}x\r\ny\rz\n",
        "\u{10FFFF}\u{FFFF}\u{7FF}\u{800}",
    ]
    for text in samples { #expect(utf16Units(of: text) == Array(text.utf16), "\(text)") }
}

@Test func decodedLineOffsets() {
    let units = Array("a🚲b\u{FFFD}c".utf16)
    let decoded = DecodedLine(units[...])
    #expect(decoded.scalars.count == 5)
    #expect((0...5).map { decoded.offsets[$0] } == [0, 1, 3, 4, 5, 6])
    let plain = DecodedLine(Array("žluť".utf16)[...])
    #expect((0...4).map { plain.offsets[$0] } == [0, 1, 2, 3, 4])
    // A lone surrogate is one scalar of one unit.
    let lone = DecodedLine([0x61, 0xD83D, 0x62][...])
    #expect(lone.scalars.count == 3 && (0...3).map { lone.offsets[$0] } == [0, 1, 2, 3])
    // A pair after a lone surrogate.
    let mixed = DecodedLine([0xDC00, 0xD83D, 0xDEB2, 0x62][...])
    #expect(mixed.scalars.count == 3 && (0...3).map { mixed.offsets[$0] } == [0, 1, 3, 4])
}

@Test func tableCellCountMatchesTheCells() {
    let rows = [
        "| a | b |", "a | b", "|", "||", "| |", "a|", "|a", "  | a |  ", "a \\| b", "| a \\| b |", "a || b", "plain",
        "",
        "|  |  |", "| x |  ",
    ]
    for row in rows {
        let s = Array(row.unicodeScalars)
        #expect(tableCellCount(s, from: 0) == tableCells(s, from: 0)?.count, "\(row)")
    }
}
