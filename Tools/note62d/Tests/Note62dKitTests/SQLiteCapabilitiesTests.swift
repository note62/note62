import Foundation
import Testing

@testable import Note62dKit

@Suite("SQLite capabilities at start")
struct SQLiteCapabilitiesTests {
    @Test func versionsAreParsedAndCompared() {
        #expect(SQLiteVersion(parsing: "3.45.1") == SQLiteVersion(3, 45, 1))
        #expect(SQLiteVersion(parsing: "3.46") == SQLiteVersion(3, 46, 0))
        #expect(SQLiteVersion(parsing: "3.45.1.2") == SQLiteVersion(3, 45, 1))
        #expect(SQLiteVersion(parsing: "") == nil)
        #expect(SQLiteVersion(parsing: "3") == nil)
        #expect(SQLiteVersion(parsing: "3.x.1") == nil)
        #expect(SQLiteVersion(parsing: "3.-1.1") == nil)
        #expect(SQLiteVersion(3, 9, 0) < SQLiteVersion(3, 10, 0))
        #expect(SQLiteVersion(3, 55, 0) > SQLiteVersion(3, 38, 5))
        #expect(SQLiteVersion(3, 55, 0).description == "3.55.0")
    }

    @Test func thisSQLiteHasWhatTheIndexNeeds() throws {
        let capabilities = try SQLiteCapabilities.check()
        let version = try #require(SQLiteVersion(parsing: capabilities.version))
        #expect(version >= SQLiteCapabilities.minimumVersion)
        #expect(capabilities.description.hasPrefix("SQLite \(capabilities.version) ("))
    }

    @Test func aTooOldVersionIsRefusedWithAClearMessage() {
        let error = #expect(throws: SQLiteCapabilityError.self) {
            try SQLiteCapabilities.check(minimum: SQLiteVersion(99, 0, 0))
        }
        #expect(error?.message.contains("is too old") == true)
        #expect(error?.message.contains("needs 99.0.0 or newer") == true)
        #expect(error?.message.contains("Docker image") == true)
    }

    @Test func aMissingTokenizerIsRefusedWithAClearMessage() {
        let error = #expect(throws: SQLiteCapabilityError.self) {
            try SQLiteCapabilities.check(tokenizer: "no_such_tokenizer")
        }
        #expect(error?.message.contains("no FTS5 or no 'no_such_tokenizer' tokenizer") == true)
    }

    @Test func aTokenizerThatDoesNotFoldDiacriticsIsRefused() {
        // `remove_diacritics 0` keeps them, so "ukol" does not find "úkol".
        let error = #expect(throws: SQLiteCapabilityError.self) {
            try SQLiteCapabilities.check(tokenizer: "unicode61 remove_diacritics 0")
        }
        #expect(error?.message.contains("does not fold diacritics") == true)
    }
}
