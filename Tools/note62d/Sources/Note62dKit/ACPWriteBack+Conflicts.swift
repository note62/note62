import Foundation
import SyncKit
import VaultKit

/// The names of conflict copies and what the client is told about a conflict.
extension ACPWriteBack {
    /// Remembers a conflict for the client: the name the agent's version will be saved under (unless the note was
    /// deleted, then nothing is saved).
    func notice(of path: String, in copy: ACPWorkingCopy, saved: Bool, _ report: inout ACPSyncReport) async {
        var name: String?
        if saved {
            name = copy.plannedConflictName(path)
            if name == nil, let free = try? await freeConflictName(for: path, in: copy) {
                copy.planConflictName(free, for: path)
                name = free
            }
        }
        guard !report.conflictNotices.contains(where: { $0.path == path }) else { return }
        report.conflictNotices.append(ACPConflictNotice(path: path, copy: name, deleted: !saved))
    }

    /// The name told to the client when it is still free, otherwise a free one.
    func savedName(for path: String, in copy: ACPWorkingCopy) async throws -> String {
        if let planned = copy.plannedConflictName(path), refusal(planned, in: copy) == nil {
            if try await service.store.lookup(planned) == nil { return planned }
        }
        return try await freeConflictName(for: path, in: copy)
    }

    func freeConflictName(for path: String, in copy: ACPWorkingCopy) async throws -> String {
        let parts = VaultPath.components(service.vault.existingSpelling(of: path))
        let file = parts.last ?? path
        var stem = file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let label = "\(language.conflictWord) \(agentName) \(formatter.string(from: clock()))"
        // A name has at most 255 bytes: room is kept for the label, the largest number and the extension, and the
        // original name is shortened at the border of a character.
        let tail = " (\(label) 100).md"
        while stem.utf8.count + tail.utf8.count > 255, !stem.isEmpty { stem.removeLast() }
        stem = stem.trimmingCharacters(in: .whitespaces)
        let folder = parts.dropLast().joined(separator: "/")
        for number in 1...100 {
            let name = number == 1 ? "\(stem) (\(label)).md" : "\(stem) (\(label) \(number)).md"
            let candidate = VaultPath.join(folder, name)
            // The same rules as for any path that is written: a locked twin (`X.md.n62lock`) or a hidden place
            // means another name.
            if refusal(candidate, in: copy) != nil { continue }
            if try await service.store.lookup(candidate) == nil { return candidate }
        }
        throw DAVStore.Failure.conflict
    }
}
