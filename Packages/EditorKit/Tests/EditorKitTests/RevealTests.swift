import Foundation
import Testing

@testable import EditorKit

@MainActor
private final class RevealBuffer: EditorBuffer {
    var text = ""
    var revealed: [NSRange] = []

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func reveal(_ range: NSRange) { revealed.append(range) }
}

@MainActor
@Suite struct RevealTests {
    private let text = "first\nsecond\nthird"

    @Test func revealsTheLineOfAnAttachedEditor() {
        let session = EditorSession(text: text)
        let buffer = RevealBuffer()
        session.attach(buffer)
        session.reveal(line: 1)
        #expect(buffer.revealed == [NSRange(location: 6, length: 7)])
        session.reveal(line: 2)
        #expect(buffer.revealed.last == NSRange(location: 13, length: 5))
    }

    @Test func aLineBeyondTheEndSelectsTheLastLine() {
        let session = EditorSession(text: text)
        let buffer = RevealBuffer()
        session.attach(buffer)
        session.reveal(line: 99)
        #expect(buffer.revealed == [NSRange(location: 13, length: 5)])
    }

    @Test func aRequestBeforeAttachingWaitsForTheEditor() {
        let session = EditorSession(text: text)
        session.reveal(line: 0)
        let buffer = RevealBuffer()
        session.attach(buffer)
        #expect(buffer.revealed == [NSRange(location: 0, length: 6)])
        // It is used once.
        session.detach()
        let other = RevealBuffer()
        session.attach(other)
        #expect(other.revealed.isEmpty)
    }
}
