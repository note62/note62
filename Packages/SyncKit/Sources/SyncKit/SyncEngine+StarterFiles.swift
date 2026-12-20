import Foundation
import LockKit
import VaultKit

extension SyncEngine {
    /// The files the app wrote into a new vault itself (the welcome note, `AGENTS.md` of the wizard, see
    /// ``SyncLocalStore/starterFiles()``) are not meant for a server that already holds a vault: a second device that
    /// joins it would otherwise add them to every device.
    ///
    /// Decided once, on the first run of an account (nothing is known about the remote yet) after the remote has been
    /// listed and before anything is transferred:
    /// - the remote holds files: every starter file that is still at its recorded path with the recorded content
    ///   is moved to the vault trash and takes no part in the run. A file that was changed or moved is a note.
    /// - the remote is empty: the files are notes and go up as usual.
    ///
    /// The record is dropped afterwards in both cases, and on every later run, so a file is never taken for a starter
    /// file by a run that comes later. A run that fails before the listing leaves the record for the next one.
    func removeUntouchedStarterFiles() async {
        let recorded = await local.starterFiles()
        guard !recorded.isEmpty else { return }
        // Lock state files are metadata: a server that holds nothing else is as good as empty.
        let remoteHoldsFiles = remoteView.entries.keys.contains {
            !LockStatePaths.isSynced($0) && !SnippetPaths.isSnippet($0)
        }
        let firstRun = state.entries.isEmpty
        if firstRun && remoteHoldsFiles {
            for starter in recorded {
                let path = VaultPath.normalized(starter.path)
                guard let info = localInfos[path], !skippedPaths.contains(path),
                    let data = try? await local.read(localNames[path] ?? info.path),
                    ContentHash.sha256Hex(data) == starter.sha256
                else { continue }
                do {
                    try await local.trash(localNames[path] ?? info.path)
                } catch {
                    // Left where it is: it is a note then, and the run treats it like one.
                    continue
                }
                localInfos[path] = nil
                localNames[path] = nil
                localHashes[path] = nil
                report.removedStarterFiles.append(path)
            }
        }
        await local.forgetStarterFiles()
    }
}
