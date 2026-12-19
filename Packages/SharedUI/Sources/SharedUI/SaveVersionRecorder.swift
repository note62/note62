import Foundation
import SyncKit

/// Keeps a version of a note when the editor saves it (docs/06, "Historie verzí"): the history decides by its own
/// interval (10 minutes per file) whether the save leaves a version. It works with or without synchronization, since
/// the history is the one instance of the folder (``SharedVersionHistories``).
///
/// Never in the way of the save: the version is written off the main thread after the file was written, and a failure
/// of the history is dropped (the file is already safe).
public struct SaveVersionRecorder: Sendable {
    private let history: any VersionHistory

    public init(history: any VersionHistory) {
        self.history = history
    }

    /// The history folder of a vault, shared with the synchronization and the write tools of the MCP server.
    public init(directory: URL, deviceName: String) {
        self.init(history: SharedVersionHistories.history(directory: directory, deviceName: deviceName))
    }

    /// Hands the text that was stored for `path` to the history; returns the task so a test can wait for it.
    @discardableResult
    public func record(path: String, text: String) -> Task<Void, Never> {
        let history = history
        let data = Data(text.utf8)
        return Task.detached(priority: .utility) {
            _ = try? await history.recordSave(path: path, data: data)
        }
    }
}
