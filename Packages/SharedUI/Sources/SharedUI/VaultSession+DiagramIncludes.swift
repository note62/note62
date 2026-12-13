import Foundation
import LockKit
import PreviewKit
import VaultKit

extension VaultSession {
    /// What the `!include` lines of the PlantUML diagrams in `text` stand for (docs/04): the bundled C4-PlantUML
    /// library, or files of the vault, relative to `notePath`. The files are read off the main thread, up to
    /// ``PlantUMLIncludeResolver/maxFileBytes`` each, and never outside the vault. A file in a locked folder is read
    /// only while the notes are unlocked. Empty (without reading anything) when the text has no `!include`.
    func diagramIncludes(in text: String, notePath: String) async -> [String: PreviewDiagramInclude] {
        guard PlantUMLIncludeResolver.mayContainInclude(text) else { return [:] }
        let vault = vault
        let folders = markedFolders
        let isUnlocked = locks.currentSession != nil
        let resolver = PlantUMLIncludeResolver { path in
            if !isUnlocked, LockedFolderStorage.isLocked(folder: VaultPath.parent(of: path), among: folders) {
                return .locked
            }
            do {
                return .text(try vault.readNote(at: path, maxBytes: PlantUMLIncludeResolver.maxFileBytes))
            } catch VaultError.notFound {
                return .notFound
            } catch VaultError.fileTooLarge {
                return .tooLarge
            } catch {
                return .unreadable
            }
        }
        return await OffMain.job { resolver.resolve(in: text, from: notePath) }.value
    }
}
