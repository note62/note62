import Testing

@testable import MCPKit

@Suite struct BrokenHeaderToolTests {
    @Test(arguments: ["---\nid: c\nBody\n", "id: c\n---\nBody\n", "\u{2014}\nid: c\n\u{2014}\n"])
    func setPropertiesAddsNoHeaderAboveABrokenOne(text: String) {
        #expect(throws: (any Error).self) {
            try settingProperties(in: text, set: [("status", ["status: x"])], remove: [])
        }
    }
}
