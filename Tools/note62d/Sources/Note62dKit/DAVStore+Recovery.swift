import Foundation
import VaultKit

// MARK: Start-up

extension DAVStore {
    /// Replaces the folder `destination` with `source`. The old folder is set aside under a name that says where it
    /// came from (a note next to it), so that a crash in the middle can be undone at the next start.
    func replaceFolder(source sourceURL: URL, destination destinationURL: URL, path to: [String]) throws {
        let parent = destinationURL.deletingLastPathComponent()
        let asideName = Self.asidePrefix + UUID().uuidString
        let aside = parent.appendingPathComponent(asideName)
        let note = parent.appendingPathComponent(asideName + Self.asideNoteSuffix)
        let noteDescriptor = open(note.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard noteDescriptor >= 0 else { throw Failure.io("note") }
        let noteHandle = FileHandle(fileDescriptor: noteDescriptor, closeOnDealloc: true)
        do {
            try noteHandle.write(contentsOf: Data(destinationURL.lastPathComponent.utf8))
            try noteHandle.close()
        } catch {
            try? FileManager.default.removeItem(at: note)
            throw Failure.io("note")
        }
        do {
            try moveItem(destinationURL, aside)
        } catch {
            try? FileManager.default.removeItem(at: note)
            throw error
        }
        do {
            try moveItem(sourceURL, destinationURL)
        } catch {
            if (try? moveItem(aside, destinationURL)) == nil {
                log(
                    "could not put back the folder '\(to.joined(separator: "/"))': it is set aside as \(asideName)"
                )
            } else {
                try? FileManager.default.removeItem(at: note)
            }
            throw error
        }
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.removeItem(at: note)
    }

    /// Cleans up what a crash left behind, before serving:
    /// - a folder that was set aside while it was being replaced goes back to its place when nothing took it (else
    ///   it is deleted: the move had worked),
    /// - temporary files of uploads (`.n62d-tmp-*`) older than a minute are deleted.
    ///
    /// Only the visible part of the vault is looked at (not `.note62/`, not the excluded folders), and only files with
    /// the prefix of this server: the names of other programs are left alone.
    func removeOrphanedTemporaryFiles(olderThan age: TimeInterval = 60, now: Date = Date()) {
        let fileManager = FileManager.default
        guard (try? verifyRoot()) != nil else { return }
        func visit(_ folder: URL, _ parts: [String]) {
            guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names.sorted() {
                let url = folder.appendingPathComponent(name)
                if name.hasPrefix(Self.asidePrefix) {
                    if !name.hasSuffix(Self.asideNoteSuffix) { restoreAside(url, in: folder, parts: parts) }
                } else if name.hasPrefix(Self.temporaryPrefix) {
                    let modified =
                        (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? nil
                    if let modified, now.timeIntervalSince(modified) > age { try? fileManager.removeItem(at: url) }
                } else if !isHidden(parts + [name]) {
                    let entry = (try? attributes(url, path: "")) ?? nil
                    if entry?.isDirectory == true { visit(url, parts + [name]) }
                }
            }
        }
        visit(root, [])
    }

    private func restoreAside(_ aside: URL, in folder: URL, parts: [String]) {
        let fileManager = FileManager.default
        let note = folder.appendingPathComponent(aside.lastPathComponent + Self.asideNoteSuffix)
        guard let data = try? Data(contentsOf: note), let name = String(data: data, encoding: .utf8),
            !name.isEmpty, !name.contains("/")
        else {
            let place = (parts + [aside.lastPathComponent]).joined(separator: "/")
            log("a folder set aside by an interrupted move has no note and is left alone: \(place)")
            return
        }
        // The note is deleted only when the folder is back (or deleted); else the next start tries again.
        let target = folder.appendingPathComponent(name)
        if (try? attributes(target, path: "")) == .some(nil) {
            if (try? moveItem(aside, target)) == nil {
                log("could not put back the folder '\((parts + [name]).joined(separator: "/"))'")
                return
            }
        } else if (try? fileManager.removeItem(at: aside)) == nil {
            return
        }
        try? fileManager.removeItem(at: note)
    }
}

// MARK: Journals

extension DAVStore {
    /// Removes the item for good. When it is the mark of a journal (a client deleted the journal), what an agent moved
    /// from the journal to the trash of this vault keeps it there (ADR 0015).
    func removeKeepingJournals(_ url: URL, _ parts: [String]) throws {
        if parts.count == 3, parts[0] == Vault.metadataFolderName, parts[1] == "journals" {
            try JournalStore(vault: try Vault.open(at: root)).keepForTrash(markNamed: parts[2])
        }
        try FileManager.default.removeItem(at: url)
    }
}
