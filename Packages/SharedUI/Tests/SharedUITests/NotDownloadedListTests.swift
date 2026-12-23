import Testing

@testable import SharedUI

@Suite struct NotDownloadedListTests {
    @Test func aLongListIsCutAndLockedNotesLoseTheirExtensions() {
        let paths = ["a/Secret.md.n62lock", "B.md", "C.pdf", "d/E.md", "F.md", "G.md", "H.md"]
        let list = NotDownloadedList(paths: paths)
        #expect(list.names == ["Secret", "B.md", "C.pdf", "E.md", "F.md"])
        #expect(list.count == 7 && list.hiddenCount == 2)
        #expect(NotDownloadedList(paths: []).hiddenCount == 0)
    }
}
