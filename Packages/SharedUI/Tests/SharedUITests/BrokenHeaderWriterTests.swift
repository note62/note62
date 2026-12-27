import Foundation
import Testing

@testable import SharedUI
@testable import VaultKit

@MainActor
@Suite struct BrokenHeaderWriterTests {
    /// The same for a header that is edited as a property or filled from a template: no second one.
    @Test func noOtherWriterAddsAHeaderAboveABrokenOne() {
        for broken in ["---\nid: c\nBody\n", "id: c\n---\nBody\n", "\u{2014}\nid: c\n\u{2014}\nBody\n"] {
            #expect(FrontmatterEditing.setting(.text("x"), for: "status", in: broken) == nil, "\(broken)")
            let edit = TemplateInsertion.edit(
                inserting: RenderedTemplate(
                    text: "---\nstatus: new\n---\n", cursorLine: nil, cursorOffset: nil, folder: nil),
                into: broken,
                selection: NSRange(location: (broken as NSString).length, length: 0))
            #expect(!edit.replacement.contains("status"), "\(broken)")
        }
    }
}
