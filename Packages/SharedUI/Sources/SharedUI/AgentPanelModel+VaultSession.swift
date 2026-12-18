import AgentKit
import Foundation
import IntelligenceKit
import VaultKit

extension AgentPanelModel {
    /// A model for a vault window: the open note and its selection come from the session.
    public convenience init(
        session: VaultSession, settings: AgentSettingsModel, providerFactory: ProviderFactory? = nil,
        providerBuilder: ProviderBuilder? = nil,
        onDevice: any OnDeviceModel = SystemOnDeviceModel.make(),
        acpLauncher: @escaping ACPAgentLauncher = ACPLauncher.system, isSandboxed: Bool = ACPSupport.isSandboxed,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { _ in [] },
        historyDirectory: URL? = nil
    ) {
        self.init(
            vault: session.vault, settings: settings,
            indexProvider: { [weak session] in
                // Only a finished synchronization makes the index complete: the tools read it without waiting.
                session?.indexState == .ready ? session?.index : nil
            },
            context: { [weak session] in
                guard session?.externalFile == nil, let note = session?.openNote else { return AgentComposerContext() }
                let selection = note.selectedText.map { AgentContext.Selection(path: note.path, text: $0) }
                return AgentComposerContext(note: note.path, selection: selection, noteToken: ObjectIdentifier(note))
            },
            willSend: { [weak session] path in
                // `saveNow()` only queues the write; the agent reads the file, so the write has to be done.
                guard let note = session?.openNote, path == nil || note.path == path else { return true }
                note.flushNow()
                return !note.isDirty
            }, providerFactory: providerFactory, providerBuilder: providerBuilder, onDevice: onDevice,
            acpLauncher: acpLauncher, isSandboxed: isSandboxed, mcpServers: mcpServers,
            vaultChanges: session.changes(), protectedPaths: { [weak session] in session?.protectedPaths ?? [] },
            history: historyDirectory.map { AgentHistoryConfiguration(session: session, directory: $0) })
        hasUnsavedEdits = { [weak session] in session?.openNote?.isDirty ?? false }
        // What a remote agent changes on the server comes into the vault with the synchronization.
        if let sync = session.sync {
            attachSyncRuns(
                sync.reports.stream(), requestSync: { [weak sync] in Task { await sync?.syncNow() } },
                // Twice inside: a run that was going when it is called may have looked at the vault before the last edit.
                syncPending: { [weak sync] in
                    guard let sync else { return .ready }
                    return await sync.synchronizeBeforeConnecting()
                },
                published: { [weak sync] in sync?.reports.publishedCount ?? 0 })
        }
    }
}
