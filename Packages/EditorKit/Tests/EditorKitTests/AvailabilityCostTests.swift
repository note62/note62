#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// A text that counts how many characters are read from it.
final class CountingText: NSString, @unchecked Sendable {
    private let base: NSString
    nonisolated(unsafe) var reads = 0

    init(_ text: String) {
        base = text as NSString
        super.init()
    }

    override init() {
        base = ""
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    required convenience init(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) {
        self.init(propertyList as? String ?? "")
    }

    required convenience init(itemProviderData data: Data, typeIdentifier: String) throws {
        self.init(String(bytes: data, encoding: .utf8) ?? "")
    }

    override var length: Int { base.length }

    override func character(at index: Int) -> unichar {
        reads += 1
        return base.character(at: index)
    }
}

/// The buttons above the keyboard are asked at every change of the text and the selection: what they ask must
/// not depend on the length of the note.
@Suite struct AvailabilityCostTests {
    private static let lineCount = 50_000
    private static let note = (0..<lineCount).map { "line \($0)" }.joined(separator: "\n")

    @Test func theTaskButtonReadsOnlyTheSelectedLines() {
        let text = CountingText(AvailabilityCostTests.note)
        #expect(EditorCommands.canInsertTask(in: text, selection: NSRange(location: 2, length: 0)))
        #expect(text.reads < 200, "\(text.reads) characters read")
    }

    @Test func theTaskButtonInTheMiddleOfTheNoteReadsOnlyItsLine() {
        let text = CountingText(AvailabilityCostTests.note)
        let middle = text.length / 2
        _ = EditorCommands.canInsertTask(in: text, selection: NSRange(location: middle, length: 0))
        #expect(text.reads < 200, "\(text.reads) characters read")
    }

    @Test(arguments: [EditorCommand.outdent, .wrap(.bold), .wrap(.italic), .link, .insertTag, .insertDate])
    func theOtherButtonsReadOnlyTheSelectedLines(command: EditorCommand) {
        let text = CountingText(AvailabilityCostTests.note)
        let selection = NSRange(location: text.length / 2, length: 0)
        _ = EditorCommands.edit(command, in: text, selection: selection, context: EditorContext(lineKind: .plain))
        #expect(text.reads < 400, "\(command): \(text.reads) characters read")
    }
}

@MainActor @Suite struct AvailabilityOfTheLastLineTests {
    private func makeCore(_ text: String) -> EditorCore {
        let core = EditorCore(
            storage: NSTextStorage(), session: EditorSession(text: text, clock: ManualClock()),
            configuration: EditorConfiguration(), appearance: .light)
        core.highlight.load(text)
        core.highlight.styleAllNow()
        return core
    }

    /// The empty last line of the note is told by tokenizing a copy of the whole note: not for a hint.
    @Test func theEmptyLastLineIsNotLookedUp() {
        let text = "a\n"
        let core = makeCore(text)
        #expect(core.highlight.settledLineKind(at: (text as NSString).length) == nil)
        #expect(core.highlight.settledLineKind(at: 0) == .plain)
        #expect(core.isAvailable(.insertTask, selection: NSRange(location: 2, length: 0)))
    }
}
#endif
