import Testing

@testable import VaultKit

/// The names of journal entries, which carry their date (ADR 0015).
@Suite struct JournalEntryNameTests {
    private func date(_ text: String) throws -> JournalDate { try #require(JournalDate(text)) }

    @Test(arguments: [
        ("2026-12-29.md", 1, false),
        ("2026-12-29 2.md", 2, false),
        ("2026-12-29 12.md.n62lock", 12, true),
        ("2026-12-29.MD", 1, false),
    ])
    func anEntryHasItsDateAndNumber(name: String, number: Int, isProtected: Bool) throws {
        let entry = try #require(JournalEntryName(fileName: name))
        #expect(entry.date == (try date("2026-12-29")))
        #expect(entry.number == number)
        #expect(entry.isProtected == isProtected)
        #expect(entry.fileName == name)
    }

    @Test func aTitleAfterTheDateIsStillAnEntry() throws {
        let entry = try #require(JournalEntryName(fileName: "2026-12-29 Trip to the hills.md"))
        #expect(entry.number == nil)
    }

    @Test(arguments: [
        "Ideas.md", "2026-12-29.txt", "2026-12-29", "2026-12-29-copy.md", "2026-02-30.md", "2026-13-01.md",
        "2026-1-01.md", "x 2026-12-29.md", "2026-12-29.n62lock", "２０２６-12-29.md",
    ])
    func otherFilesAreNoEntries(name: String) {
        #expect(JournalEntryName(fileName: name) == nil)
    }

    @Test func aLeapDayExistsOnlyInALeapYear() {
        #expect(JournalDate("2028-02-29") != nil)
        #expect(JournalDate("2100-02-29") == nil)
    }

    @Test func entriesAreOrderedByDateAndNumber() {
        let names = [
            "2026-12-29 10.md", "2027-01-01.md", "2026-12-29 Zoo.md", "2026-12-29.md", "2026-12-29 2.md.n62lock",
        ]
        let sorted = names.compactMap(JournalEntryName.init(fileName:)).sorted().map(\.fileName)
        #expect(
            sorted == [
                "2026-12-29.md", "2026-12-29 2.md.n62lock", "2026-12-29 10.md", "2026-12-29 Zoo.md",
                "2027-01-01.md",
            ])
    }

    @Test func aNewEntryTakesTheNextNumberOfItsDay() throws {
        let day = try date("2026-12-29")
        #expect(JournalEntryName.new(on: day, among: [], isProtected: false) == "2026-12-29.md")
        #expect(JournalEntryName.new(on: day, among: [], isProtected: true) == "2026-12-29.md.n62lock")
        #expect(
            JournalEntryName.new(on: day, among: ["2026-12-29.md.n62lock"], isProtected: false) == "2026-12-29 2.md")
        // After the highest number, so that the order stays the order of writing.
        #expect(
            JournalEntryName.new(on: day, among: ["2026-12-29 3.md", "2026-12-28.md"], isProtected: false)
                == "2026-12-29 4.md")
    }

    @Test func theHighestPossibleNumberDoesNotGiveATakenName() throws {
        let day = try date("2026-12-29")
        let names = ["2026-12-29 \(Int.max).md", "2026-12-29 2.md"]
        #expect(JournalEntryName.new(on: day, among: names, isProtected: false) == "2026-12-29 3.md")
    }

    @Test func anotherDateKeepsATitleAndFindsAFreeName() throws {
        let day = try date("2027-01-02")
        let titled = try #require(JournalEntryName(fileName: "2026-12-29 Zoo.md"))
        #expect(titled.fileName(on: day, among: []) == "2027-01-02 Zoo.md")
        #expect(titled.fileName(on: day, among: ["2027-01-02 zoo.md"]) == "2027-01-02 Zoo 2.md")
        let numbered = try #require(JournalEntryName(fileName: "2026-12-29 2.md.n62lock"))
        #expect(numbered.fileName(on: day, among: []) == "2027-01-02.md.n62lock")
        #expect(numbered.fileName(on: day, among: ["2027-01-02.md"]) == "2027-01-02 2.md.n62lock")
        #expect(numbered.fileName(on: numbered.date, among: ["2026-12-29 2.md.n62lock"]) == numbered.fileName)
    }

    @Test func filesAmongTheAttachmentsAreNoEntries() {
        #expect(JournalEntryName.entry(at: "2026/2026-12-29.md") != nil)
        #expect(JournalEntryName.entry(at: "attachments/2026-12-29.md") == nil)
        #expect(JournalEntryName.entry(at: "2026/Attachments/2026-12-29.md") == nil)
    }
}
