import Foundation
import Testing

@testable import SyncKit

/// The name of the local backup of an erased file must fit the file system whatever the name of the file is.
@Suite struct ErasedCopyNamesTests {
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [String(repeating: "a", count: 237) + ".md", String(repeating: "ž", count: 120) + ".md"])
    func aLongNameIsCutToFitTheFileSystem(_ name: String) {
        for counter in [0, 7, 12345] {
            let backup = ErasedCopyNames.fileName(for: "Folder/\(name)", at: date, counter: counter)
            #expect(backup.utf8.count <= ErasedCopyNames.maxNameBytes)
            #expect(backup.hasSuffix(counter == 0 ? ".n62lock" : "-\(counter).n62lock"))
            #expect(ErasedCopyNames.date(of: backup) == date)
        }
    }

    @Test func aShortNameIsKeptWhole() {
        let backup = ErasedCopyNames.fileName(for: "Folder/Note.md", at: date, counter: 2)
        #expect(backup == "\(ErasedCopyNames.stamp(date))-Note.md-2.n62lock")
    }
}
