import Foundation
import Testing

@testable import EditorKit

@MainActor
private func makeSession(_ text: String) -> (EditorSession, StringBuffer) {
    let session = EditorSession(text: text, clock: ManualClock())
    let buffer = StringBuffer()
    session.attach(buffer)
    return (session, buffer)
}

@MainActor @Suite struct SessionTextAccessTests {
    @Test func textIsTheBufferTextAndSurvivesDetach() {
        let (session, buffer) = makeSession("one")
        buffer.text += "!"
        session.userDidEdit()
        #expect(session.text == "one!")
        session.detach()
        #expect(session.text == "one!")
    }

    @Test func textChangesAreReported() {
        let (session, buffer) = makeSession("one")
        var count = 0
        session.onTextChange = { count += 1 }
        buffer.text += "!"
        session.userDidEdit()
        #expect(count == 1)
        session.open(text: "two")
        #expect(count == 2)
        session.externalChange("three")
        #expect(count == 3)
    }

    @Test func toggleTaskChangesTheTaskOnTheLine() {
        let (session, buffer) = makeSession("# T\n- [ ] one\n- [ ] two\n")
        #expect(session.toggleTask(atLine: 2))
        #expect(buffer.text.contains("- [ ] one\n- [x] two"))
        #expect(!session.toggleTask(atLine: 0))
        #expect(!session.toggleTask(atLine: 99))
    }
}
