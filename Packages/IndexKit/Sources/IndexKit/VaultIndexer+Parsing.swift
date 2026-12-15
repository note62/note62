import Foundation
import VaultKit

extension VaultIndexer {
    // MARK: Parsing

    func parse(_ batch: [WorkItem]) async throws -> [NoteWrite.Kind] {
        let vault = self.vault
        let workers = max(1, min(configuration.concurrency, batch.count))
        return try await withThrowingTaskGroup(of: [(Int, NoteWrite.Kind)].self) { group in
            for worker in 0..<workers {
                group.addTask {
                    var output: [(Int, NoteWrite.Kind)] = []
                    var position = worker
                    while position < batch.count {
                        try Task.checkCancellation()
                        output.append((position, try Self.load(batch[position], vault: vault)))
                        position += workers
                    }
                    return output
                }
            }
            var all: [(Int, NoteWrite.Kind)] = []
            for try await part in group { all += part }
            return all.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Reads a note the way VaultKit does (`openat` with `O_NOFOLLOW` along the path), so that a link put in place
    /// of the note or of a folder after the scan is not followed. The hash is the one of the text as VaultKit gives
    /// it (UTF-8 without a BOM), the same for every run.
    static func load(_ work: WorkItem, vault: Vault) throws -> NoteWrite.Kind {
        let item = work.item
        let text: String
        do {
            text = try vault.readNote(at: item.path)
        } catch VaultError.symbolicLink {
            return .problem(
                path: item.path, kind: .symbolicLink, message: "symbolic links are not followed", mtime: item.mtime,
                size: item.size)
        } catch VaultError.notUTF8 {
            return .problem(
                path: item.path, kind: .notUTF8, message: "invalid UTF-8", mtime: item.mtime, size: item.size)
        } catch let error as VaultError where error.isRootChange {
            throw error  // the vault is gone, not the file: nothing may be removed because of it
        } catch {
            return .problem(
                path: item.path, kind: .unreadable, message: (error as NSError).localizedDescription,
                mtime: item.mtime, size: item.size)
        }
        let hash = noteContentHash(text)
        if hash == work.existingHash { return .unchanged(path: item.path, mtime: item.mtime, size: item.size) }
        return .parsed(
            NoteParser.parse(text: text, path: item.path, mtime: item.mtime, size: item.size, hash: hash))
    }
}

extension VaultError {
    /// The vault folder itself is not what it was (moved, replaced, unmounted).
    fileprivate var isRootChange: Bool {
        if case .vaultRootChanged = self { return true }
        return false
    }
}
