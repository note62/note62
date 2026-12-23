import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A text view stand-in that counts the edits of the user: each one is one step of undo.
@MainActor
private final class CountingBuffer: EditorBuffer {
    var text = ""
    var edits = 0
    weak var session: EditorSession?

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {
        edits += 1
        replace(edit.range, with: edit.replacement)
        session?.userDidEdit()
    }
}

private let locale = Locale(identifier: "en_US")

private let properties = """
    ---
    title: Plan
    count: 3
    due: 2026-12-10
    at: 2026-12-10T09:30:00Z
    done: false
    items: [a]
    tags: [garden]
    link: "[[Other]]"
    ---
    Body

    """

@MainActor
private struct Fixture {
    let folder: TempFolder
    let session: VaultSession
    let buffer = CountingBuffer()
    let model = NotePropertiesModel()

    init(_ text: String = properties, other: String = "---\ntitle: Other\n---\n") async throws {
        folder = try TempFolder()
        try folder.write("A.md", text)
        try folder.write("B.md", other)
        session = try await makeSession(folder)
        await open("A.md")
        let note = try #require(session.openNote)
        buffer.session = note.editor
        note.editor.attach(buffer)
        model.read(note)
    }

    func open(_ path: String) async {
        session.open(path)
        _ = await eventually { session.openNote?.path == path }
    }

    func value(_ key: String) -> PropertyValue? {
        model.state.properties.first { $0.key == key }?.value
    }

    func property(_ key: String) throws -> Property {
        try #require(model.state.properties.first { $0.key == key })
    }

    func type(_ text: String, in key: String) throws {
        model.type(text, in: try property(key), locale: locale)
    }

    func commit(_ key: String) { model.commit(key, in: session, locale: locale) }
}

@MainActor
@Suite struct NotePropertiesModelTests {
    @Test func everyTypeIsChangedAsOneEditEach() async throws {
        let fixture = try await Fixture()
        for (key, input) in [
            ("title", "New"), ("count", "4.5"), ("due", "1/2/2027"), ("at", "2027-01-02T10:00:00Z"),
            ("link", "https://example.com"),
        ] {
            try fixture.type(input, in: key)
            fixture.commit(key)
        }
        fixture.model.set(.bool(true), for: "done", in: fixture.session)
        fixture.model.set(.list(["a", "b"]), for: "items", in: fixture.session)
        fixture.model.set(.tags([]), for: "tags", in: fixture.session)
        #expect(fixture.value("title") == .text("New"))
        #expect(fixture.value("count") == .number("4.5"))
        #expect(fixture.value("due") == .date("2027-01-02"))
        #expect(fixture.value("at") == .dateTime("2027-01-02T10:00:00Z"))
        #expect(fixture.value("link") == .link("https://example.com"))
        #expect(fixture.value("done") == .bool(true))
        #expect(fixture.value("items") == .list(["a", "b"]))
        #expect(fixture.value("tags") == .tags([]))
        #expect(fixture.buffer.edits == 8)
        fixture.model.add(.number, named: " size ", in: fixture.session)
        fixture.model.remove("title", in: fixture.session)
        #expect(fixture.value("size") == .number("0"))
        #expect(fixture.value("title") == nil)
        #expect(fixture.buffer.edits == 10)
        #expect(!fixture.model.isRefused)
    }

    @Test func aNameThatCannotBeUsedAddsNothing() async throws {
        let fixture = try await Fixture()
        for name in ["", "title", "id"] { fixture.model.add(.text, named: name, in: fixture.session) }
        #expect(fixture.buffer.edits == 0)
        #expect(NewPropertyKind.problem(of: " title ", existing: ["title"]) == .exists)
        #expect(NewPropertyKind.problem(of: "id", existing: []) == .unusable)
        #expect(NewPropertyKind.problem(of: " ", existing: []) == .empty)
    }

    @Test func anUnreadableNumberOrDateReturnsToThePreviousValue() async throws {
        let fixture = try await Fixture()
        for key in ["count", "due", "at"] {
            try fixture.type("soon", in: key)
            fixture.commit(key)
        }
        #expect(fixture.buffer.edits == 0)
        #expect(fixture.model.fieldText(of: try fixture.property("count"), locale: locale) == "3")
        #expect(fixture.model.fieldText(of: try fixture.property("due"), locale: locale) == "12/10/2026")
    }

    @Test func anUnfinishedValueIsWrittenWhenTheSheetCloses() async throws {
        let fixture = try await Fixture()
        try fixture.type("Unfinished", in: "title")
        fixture.model.commitAll(in: fixture.session, locale: locale)
        #expect(fixture.value("title") == .text("Unfinished"))
        #expect(fixture.buffer.edits == 1)
        fixture.model.commitAll(in: fixture.session, locale: locale)
        #expect(fixture.buffer.edits == 1)
    }

    @Test func aTypedItemIsAddedWhenTheSheetCloses() async throws {
        let fixture = try await Fixture()
        fixture.model.typeItem("b, c", in: "items")
        fixture.model.typeItem("#bike", in: "tags")
        fixture.model.commitAll(in: fixture.session, locale: locale)
        #expect(fixture.value("items") == .list(["a", "b", "c"]))
        #expect(fixture.value("tags") == .tags(["garden", "bike"]))
        #expect(fixture.model.itemText(of: "items") == "")
        #expect(fixture.buffer.edits == 2)
    }

    @Test func aDayFromTheCalendarReplacesWhatIsTyped() async throws {
        let fixture = try await Fixture()
        try fixture.type("1/2/2027", in: "due")
        fixture.model.set(.date("2027-03-04"), for: "due", in: fixture.session)
        fixture.commit("due")
        #expect(fixture.value("due") == .date("2027-03-04"))
    }

    @Test func aValueTypedForOneNoteNeverLandsInAnother() async throws {
        let fixture = try await Fixture()
        try fixture.type("Typed", in: "title")
        fixture.model.typeItem("Typed", in: "tags")
        await fixture.open("B.md")
        fixture.model.commitAll(in: fixture.session, locale: locale)
        fixture.model.set(.text("Typed"), for: "title", in: fixture.session)
        #expect(fixture.session.openNote?.editor.text.contains("title: Other\n") == true)
        #expect(fixture.session.openNote?.editor.text.contains("Typed") == false)
        // Reading the other note forgets what was typed.
        fixture.model.read(fixture.session.openNote)
        #expect(fixture.model.fieldText(of: try fixture.property("title")) == "Other")
    }

    /// The panel beside the note: a tap on another note does not take the focus from the field.
    @Test(arguments: [false, true])
    func anUnconfirmedValueIsWrittenWhenTheWindowLeavesTheNote(toAView: Bool) async throws {
        let fixture = try await Fixture()
        #expect(fixture.model.follow(fixture.session))
        try fixture.type("Typed", in: "title")
        fixture.model.typeItem("bike", in: "tags")
        if toAView {
            fixture.session.openNewView(.table)
        } else {
            await fixture.open("B.md")
        }
        let written = try String(
            contentsOf: fixture.folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(written.contains("title: Typed\n"))
        #expect(written.contains("bike"))
        #expect(fixture.session.openNote?.editor.text.contains("Typed") != true)
    }

    @Test func aRemovedPropertyDoesNotComeBack() async throws {
        let fixture = try await Fixture()
        try fixture.type("Typed", in: "title")
        let note = try #require(fixture.session.openNote)
        note.editProperties { FrontmatterEditing.removing("title", from: $0) }
        fixture.commit("title")
        #expect(!note.editor.text.contains("title:"))
    }

    @Test func aFieldThatWasNotChangedDoesNotOverwriteANewerValue() async throws {
        let fixture = try await Fixture()
        try fixture.type("Plan", in: "title")
        let note = try #require(fixture.session.openNote)
        note.editProperties { FrontmatterEditing.setting(.text("Synced"), for: "title", in: $0) }
        fixture.commit("title")
        #expect(note.editor.text.contains("title: Synced\n"))
    }

    @Test func invalidYAMLAndAFlowMappingAreNotWritten() async throws {
        for text in ["---\ntitle: [unclosed\n---\n", "---\n{title: Plan}\n---\n"] {
            let fixture = try await Fixture(text)
            fixture.model.set(.text("x"), for: "title", in: fixture.session)
            #expect(fixture.model.isRefused)
            #expect(fixture.buffer.edits == 0)
            #expect(fixture.buffer.text == text)
        }
        let flow = try await Fixture("---\n{title: Plan}\n---\n")
        #expect(flow.model.state.isReadOnly)
        #expect(flow.value("title") == .text("Plan"))
    }

    @Test func theFiguresOfInformation() {
        let counts = TextCounts(of: "one two\nthree\n")
        #expect(counts.words == 3)
        #expect(counts.characters == 14)
        #expect(counts.lines == 3)
        #expect(TextCounts(of: "") == TextCounts())
        #expect(NoteEncryption(isEncrypted: false, isUnlocked: true) == .notEncrypted)
        #expect(NoteEncryption(isEncrypted: true, isUnlocked: true) == .unlocked)
        #expect(NoteEncryption(isEncrypted: true, isUnlocked: false) == .encrypted)
    }

    @Test func typedItemsAreSplitAndAdded() {
        #expect(PropertyChips.adding("b, c d", to: ["a"], isTags: false) == ["a", "b", "c d"])
        #expect(PropertyChips.adding("#b c", to: [], isTags: true) == ["b", "c"])
        #expect(PropertyChips.adding(" , ", to: ["a"], isTags: false) == nil)
    }
}
