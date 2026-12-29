import Foundation
import Testing

@testable import TasksKit

@Suite struct RecordHeadingTests {
    @Test func onlyANoteWithTheKeyIsAHabit() {
        #expect(HabitRecord.isHabit(note: "---\nhabit: 3\n---\ntext\n"))
        #expect(HabitRecord.isHabit(note: "---\r\ntags: [a]\r\nhabit:\r\n---\r\n"))
        #expect(!HabitRecord.isHabit(note: "habit: 3\n"))
        #expect(!HabitRecord.isHabit(note: "---\nmeta:\n  habit: 3\n---\n"))
        #expect(!HabitRecord.isHabit(note: "---\nhabits: 3\n---\n"))
        #expect(!HabitRecord.isHabit(note: "---\ntitle: x\n---\nhabit: 3\n"))
    }

    @Test func theWordOfTheRecordHeading() {
        func word(_ line: String) -> String? {
            HabitRecord.headingWord(inLine: line).map { (line as NSString).substring(with: $0) }
        }
        #expect(word("## !record") == "!record")
        #expect(word("# !Record ##\n") == "!Record")
        #expect(word("> ###### !RECORD") == "!RECORD")
        #expect(word("## !record of the week") == nil)
        #expect(word("## [!record]") == nil)
        #expect(word("!record") == nil)
        #expect(word("    ## !record") == nil)
        #expect(word("##!record") == nil)
    }
}
