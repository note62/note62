import Foundation

extension VaultSession {
    /// Saves the text of a conversation as a new note `name` (without `.md`) in the Inbox folder. The note goes
    /// through the same way as a quick capture: a taken name gets a number, a protected Inbox gets an encrypted note,
    /// and a file that is there is never replaced. The note is not opened.
    @discardableResult
    public func saveConversationToInbox(name: String, text: String) async throws -> CapturedNote {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        return CapturedNote(path: try await writeCapturedNote(title: name, text: text), attachments: [])
    }
}
