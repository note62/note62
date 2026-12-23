import VaultKit

extension VaultSession {
    /// The rules of the vault for agents: `AGENTS.md` in its root (#683).
    public static let agentInstructionsPath = AgentInstructionChain.fileName

    /// Whether the root of the vault holds `AGENTS.md` as a plain note. A locked one (`AGENTS.md.n62lock`) is not the
    /// rules: agents never get it. Read from the tree, so it follows the file watcher without touching the disk.
    public var hasAgentInstructions: Bool {
        root.item(at: Self.agentInstructionsPath)?.isAgentInstructions == true
    }

    /// Opens a note in the editor, even when the window shows previews (#848: "Edit Agent Instructions").
    public func openForEditing(_ path: String) {
        // The window shows the editor (not the preview) whatever the default mode is, as for a new daily note. The
        // window reads the request when `noteOpenCount` goes up (a note newly shown, also from another tab); when the
        // shown note stays the same nothing reads it, so it is taken back, or it would wait for the next, unrelated
        // note. The caller sets the mode of the window itself for that case.
        let opened = noteOpenCount
        openRequests.editorCount += 1
        open(path)
        if noteOpenCount == opened { openRequests.editorCount -= 1 }
    }

    /// Opens a file the app has just written (`AGENTS.md` from the settings): the tree takes the change first, so the
    /// open does not wait for the file watcher (#752).
    public func openWritten(_ path: String) async {
        await handle([.changed(path)])
        openCreated(path)
    }
}
