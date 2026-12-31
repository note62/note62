import Foundation
import MCPKit
import SyncKit
import VaultKit

/// Runs blocking file system work off the cooperative pool.
func blockingWork<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}

/// What one application of the changes of a working copy did.
struct ACPSyncReport: Sendable, Equatable {
    var written = 0
    var deleted = 0
    var unchanged = 0
    var refused = 0
    var conflicts = 0
    var failed = 0
    var ignored = 0
    /// Changes left for the next time (`max_changes_per_sync`).
    var deferred = 0

    /// The conflicts found by this application, for the client (see ``ACPConflictNotice``).
    var conflictNotices: [ACPConflictNotice] = []

    var changedAnything: Bool { written + deleted + conflicts + refused + failed > 0 }
}

/// A write of the agent that did not go into the vault because the vault changed meanwhile: what the client is told
/// at the end of the turn (the `conflict` event, docs/13).
struct ACPConflictNotice: Sendable, Equatable {
    /// The note the agent changed or deleted.
    var path: String
    /// Where the agent's version will be saved next to the note when the session ends; nil for a deletion (nothing
    /// is saved) or when no free name was found.
    var copy: String?
    /// The agent deleted the note (rather than changed it), so nothing is saved next to it.
    var deleted = false

    /// The event as one text message of the protocol.
    var event: String {
        var fields: [String: JSONValue] = [
            "event": .string(ACPConfigure.conflictEvent), "path": .string(path),
        ]
        if let copy { fields["copy"] = .string(copy) }
        if deleted { fields["deleted"] = .bool(true) }
        return JSONValue.object(fields).serializedString()
    }
}

/// Applies the changes an agent made in its working copy to the vault, the way the server takes writes from its
/// other clients (docs/13): through the `DAVStore` (the queue and the lock every write goes through, a replaced
/// file written beside the old one and renamed, a condition on the version), after the old text went to the version
/// history of the vault, with an entry in the audit log. Never a direct write into the vault.
///
/// Only Markdown notes are applied (the same rule as the write tools: a note path that is not hidden, not protected,
/// not locked). A new note is created if nothing is there. A changed or deleted note is applied only if the vault
/// still has the content the agent was given; otherwise it is a conflict: nothing in the vault is overwritten, and when
/// the session ends the agent's version is saved next to the note as `<name> (conflict <agent> <date>).md`
/// (`konflikt` for a client in Czech), as the sync client does. Other files and folders are not applied (files are
/// counted and left in the copy).
struct ACPWriteBack: Sendable {
    let service: VaultService
    let tokenName: String
    let agentName: String
    let limits: ACPConfiguration
    let log: @Sendable (String) -> Void
    /// The language of the client, for the word in the names of conflict copies.
    var language = ACPConfigure.languageOfOlderClients
    var clock: @Sendable () -> Date = { Date() }
    /// Called just before a note is committed (the place where another client can still get in between).
    /// Whether the agent may still change the vault (the token is valid and nothing was said to be discarded). Asked
    /// before every change and again inside the commit of it, so a revocation stops a batch that is running.
    var authorized: @Sendable () -> Bool = { true }
    var beforeCommit: @Sendable (String) async -> Void = { _ in }

    private static let tool = "acp_write"

    // MARK: Applying

    /// Applies what changed in the copy since the last time. With `final` (the session ends) nothing is left for later:
    /// all notes are applied, batch after batch, up to the limit of the session.
    func apply(_ copy: ACPWorkingCopy, final: Bool) async -> ACPSyncReport {
        var report = ACPSyncReport()
        let scan = await blockingWork { copy.scan() }
        let files = scan.files
        // A folder that cannot be read says nothing about what is in it: the visible files are applied, but nothing
        // is deleted this time, and the audit log says which folders were not looked into.
        for folder in scan.unreadable {
            report.failed += 1
            await record(folder, .failed, "the folder of the working copy could not be read, no deletion applied")
        }
        if !scan.unreadable.isEmpty {
            log("a folder of the working copy of an agent could not be read, its deletions are not applied")
        }
        var writes: [String] = []
        for (path, file) in files.sorted(by: { $0.key < $1.key }) {
            if let base = copy.base(of: path), base.size == file.size, base.changed == file.changed { continue }
            if copy.isSettled(path, file) { continue }
            // Only notes count against the limit: other files and refused paths are looked at once.
            guard path.lowercased().hasSuffix(".md") else {
                report.ignored += 1
                copy.settle(path, file)
                continue
            }
            if let reason = refusal(path, in: copy) {
                await record(path, .refused, reason)
                report.refused += 1
                copy.settle(path, file)
                continue
            }
            writes.append(path)
        }
        // Only notes are deleted (a gone attachment is just forgotten), and a path that may not be touched is refused
        // here, so that neither takes a place of a deletion that will happen.
        var deletes: [String] = []
        if scan.unreadable.isEmpty {
            for path in copy.basePaths.filter({ files[$0] == nil }).sorted() {
                if !path.lowercased().hasSuffix(".md") {
                    copy.dropBase(path)
                } else if let reason = refusal(path, in: copy) {
                    copy.dropBase(path)
                    await record(path, .refused, reason)
                    report.refused += 1
                } else {
                    deletes.append(path)
                }
            }
        }
        guard !writes.isEmpty || !deletes.isEmpty || (final && !copy.conflicts.isEmpty) else { return report }
        do {
            // Like the write tools: no change that cannot be logged.
            try await service.audit.prepare()
        } catch {
            log("the audit log cannot be written, so the changes of an agent are not applied: \(error)")
            report.failed += writes.count + deletes.count
            return report
        }
        await applyWrites(writes, final: final, files: files, in: copy, report: &report)
        await applyDeletes(deletes, final: final, in: copy, report: &report)
        if final { await saveConflicts(of: copy, report: &report) }
        return report
    }

    private func applyWrites(
        _ writes: [String], final: Bool, files: [String: ACPCopyFile], in copy: ACPWorkingCopy,
        report: inout ACPSyncReport
    ) async {
        let cap = limits.maxChangesPerSession
        let batch = max(1, limits.maxChangesPerSync)
        // The limit counts notes that were written, not paths that were looked at: a note without a change of
        // content, a refused one or one in conflict leaves the room for the next. Attempts are limited per sync only.
        var index = 0
        var attempts = 0
        while index < writes.count, copy.applied < cap, final || attempts < batch, authorized() {
            await write(writes[index], scanned: files[writes[index]], in: copy, report: &report)
            index += 1
            attempts += 1
        }
        let rest = writes[index...]
        guard !rest.isEmpty else { return }
        guard authorized() else {
            await discardRevoked(rest, report: &report)
            return
        }
        guard copy.applied >= cap else {
            report.deferred += rest.count
            return
        }
        // Over the limit of the session: never applied, said path by path so the owner can find them.
        for path in rest {
            await record(path, .refused, "not applied, more than \(cap) notes in one session")
            report.refused += 1
            if let file = files[path] { copy.settle(path, file) }
        }
    }

    /// Deletions are applied up to a lower limit than writes: a wrongly emptied copy must not empty the vault, and the
    /// deletion spreads to every device. The notes over the limit stay in the vault (and are named in the audit log
    /// when the session ends).
    private func applyDeletes(
        _ deletes: [String], final: Bool, in copy: ACPWorkingCopy, report: inout ACPSyncReport
    ) async {
        // The limit counts the notes that were deleted, not the paths that were looked at.
        let cap = max(0, limits.maxDeletesPerSync)
        let before = report.deleted
        var index = 0
        while index < deletes.count, report.deleted - before < cap, authorized() {
            await delete(deletes[index], in: copy, report: &report)
            index += 1
        }
        let rest = deletes[index...]
        guard !rest.isEmpty else { return }
        guard authorized() else {
            await discardRevoked(rest, report: &report)
            return
        }
        if final {
            for path in rest {
                await record(path, .refused, "not deleted, more than \(cap) deletions in one go")
                report.refused += 1
            }
        } else {
            report.deferred += rest.count
        }
    }

    /// The trust in the agent ended (the token was revoked or changed): what is left is not applied, not a conflict,
    /// and every path is named in the audit log.
    private func discardRevoked(_ paths: ArraySlice<String>, report: inout ACPSyncReport) async {
        for path in paths {
            await record(path, .refused, "not applied, the token was revoked or changed")
            report.refused += 1
        }
    }

    // MARK: One note

    private func write(
        _ path: String, scanned: ACPCopyFile?, in copy: ACPWorkingCopy, report: inout ACPSyncReport
    ) async {
        // What is refused or in conflict is looked at once; it comes back when the agent changes the file again.
        func settle() { if let scanned { copy.settle(path, scanned) } }
        guard path.lowercased().hasSuffix(".md") else {
            report.ignored += 1
            return
        }
        if let reason = refusal(path, in: copy) {
            await record(path, .refused, reason)
            report.refused += 1
            return
        }
        let limit = limits.maxFileBytes
        guard let read = await blockingWork({ copy.readFile(path, limit: limit) }) else {
            await record(path, .refused, "not a plain file or larger than \(limit) bytes")
            report.refused += 1
            settle()
            return
        }
        let data = read.data
        let file = read.file
        if let problem = Self.problem(with: data) {
            await record(path, .refused, problem)
            report.refused += 1
            settle()
            return
        }
        let hash = ContentHash.sha256Hex(data)
        let base = copy.base(of: path)
        if let base, base.hash == hash {
            copy.setBase(path, hash: hash, of: file)  // only the time changed
            report.unchanged += 1
            return
        }
        // The agent may have written the name in the other Unicode form: in the vault it is the item that is there.
        let place = service.vault.existingSpelling(of: path)
        var preserved: String?
        do {
            let existing = try await service.store.lookup(place)
            guard
                let precondition = try await precondition(place, existing: existing, base: base)
            else {
                copy.markConflict(path)
                await notice(of: path, in: copy, saved: true, &report)
                report.conflicts += 1
                await record(path, .conflict, "the note changed in the vault meanwhile, kept in the vault")
                settle()
                return
            }
            preserved = precondition.version
            await beforeCommit(place)
            if existing == nil { try await ensureFolders(of: place) }
            try await upload(place, data, condition: precondition.condition)
            copy.setBase(path, hash: hash, of: file)
            copy.clearConflict(path)
            report.written += 1
            copy.countApplied()
            let what = precondition.replaced ? "replaced a note" : "created a note"
            await record(place, .applied, "\(what), \(data.count) bytes", precondition.version)
            await forgetIfLocked(place, precondition.version)
        } catch {
            let before = report.conflicts + report.refused
            // Nothing was written: the text kept in the history for it must not stay if the note was locked meanwhile.
            await forgetIfLocked(path, preserved)
            // The vault changed between the check and the commit: the version of the agent is kept for the end.
            switch error as? DAVStore.Failure {
            case .preconditionFailed?, .conflict?:
                copy.markConflict(path)
                await notice(of: path, in: copy, saved: true, &report)
            default: break
            }
            await failed(path, error, in: &report)
            if report.conflicts + report.refused > before { settle() }
        }
    }

    /// The condition of the commit, the version kept for the text that is replaced and whether there was one; nil when
    /// the vault is not what the agent started from.
    private struct Precondition {
        var condition: DAVStore.Condition
        var version: String?
        var replaced = false
    }

    private func precondition(
        _ path: String, existing: DAVStore.Entry?, base: ACPBaseEntry?
    ) async throws -> Precondition? {
        guard let base else { return existing == nil ? Precondition(condition: .createOnly) : nil }
        guard let existing, !existing.isDirectory, let current = await currentContent(path) else { return nil }
        guard ContentHash.sha256Hex(current) == base.hash else { return nil }
        // The text that is replaced is kept first; when that fails nothing is written.
        let version = try await service.agentHistory.preserve(path: path, data: current, tool: Self.tool)
        return Precondition(condition: .matches([existing.etag]), version: version, replaced: true)
    }

    private func delete(_ path: String, in copy: ACPWorkingCopy, report: inout ACPSyncReport) async {
        var preserved: String?
        guard path.lowercased().hasSuffix(".md"), let base = copy.base(of: path) else {
            copy.dropBase(path)
            return
        }
        if let reason = refusal(path, in: copy) {
            copy.dropBase(path)
            await record(path, .refused, reason)
            report.refused += 1
            return
        }
        // Only a file that is certainly gone is a deletion; a folder that became a link or cannot be looked at is not.
        guard await blockingWork({ copy.isAbsent(path) }) else {
            copy.dropBase(path)
            await record(path, .refused, "the path was replaced or cannot be looked at, not a deletion")
            report.refused += 1
            return
        }
        let place = service.vault.existingSpelling(of: path)
        do {
            guard let existing = try await service.store.lookup(place) else {
                copy.dropBase(path)  // already gone
                return
            }
            guard !existing.isDirectory, let current = await currentContent(place),
                ContentHash.sha256Hex(current) == base.hash
            else {
                copy.dropBase(path)
                await notice(of: path, in: copy, saved: false, &report)
                report.conflicts += 1
                await record(path, .conflict, "the note changed in the vault meanwhile, not deleted")
                return
            }
            preserved = try await service.agentHistory.preserve(path: place, data: current, tool: Self.tool)
            let version = preserved
            await beforeCommit(place)
            try await service.store.delete(
                place, condition: .matches([existing.etag]),
                // The agent may have made the file again since it was looked at: then it is not a deletion.
                allowed: allowed(path, also: { copy.isAbsent(path) }))
            copy.dropBase(path)
            report.deleted += 1
            await record(place, .applied, "deleted a note", version)
        } catch {
            await forgetIfLocked(path, preserved)
            if (error as? DAVStore.Failure) == .preconditionFailed {
                copy.dropBase(path)
                await notice(of: path, in: copy, saved: false, &report)
                report.conflicts += 1
                await record(path, .conflict, "the note changed in the vault meanwhile, not deleted")
            } else {
                await failed(path, error, in: &report)
            }
        }
    }

    // MARK: Conflicts

    /// Saves the agent's version of every note that conflicted next to it, once, when the session ends.
    private func saveConflicts(of copy: ACPWorkingCopy, report: inout ACPSyncReport) async {
        for path in copy.conflicts {
            guard authorized() else {
                await discardRevoked([path][...], report: &report)
                continue
            }
            let limit = limits.maxFileBytes
            guard let data = await blockingWork({ copy.readFile(path, limit: limit)?.data }),
                Self.problem(with: data) == nil, refusal(path, in: copy) == nil
            else {
                await record(path, .failed, "the version of the agent could not be saved")
                report.failed += 1
                continue
            }
            do {
                let name = try await savedName(for: path, in: copy)
                try await ensureFolders(of: name)
                try await upload(name, data, condition: .createOnly)
                copy.clearConflict(path)
                await record(path, .conflict, "the version of the agent was saved as \(name)")
            } catch {
                await failed(path, error, in: &report)
            }
        }
    }

    // MARK: Helpers

    /// Why a path may not be applied, or nil. The rules of the write tools (a note a tool may write) and the view of
    /// this session.
    func refusal(_ path: String, in copy: ACPWorkingCopy) -> String? {
        if copy.policy.isHidden(path, isDirectory: false) { return "the path is not available to agents" }
        do {
            try service.guardRules.check(path)
            return nil
        } catch let error as ToolError {
            return error.message
        } catch {
            return "the path cannot be checked"
        }
    }

    /// Text a note may hold: valid UTF-8, no NUL, not the payload of a locked note.
    static func problem(with data: Data) -> String? {
        if ACPWorkingCopy.looksLocked(data) { return "the text looks like the payload of a locked note" }
        guard String(data: data, encoding: .utf8) != nil else { return "the note is not valid UTF-8 text" }
        if data.contains(0) { return "the note contains NUL characters" }
        return nil
    }

    private func currentContent(_ path: String) async -> Data? {
        let vault = service.vault
        let limit = limits.maxFileBytes
        return await blockingWork {
            guard let url = try? vault.url(for: path) else { return nil }
            return ACPWorkingCopy.contents(of: url, limit: limit)
        }
    }

    private func ensureFolders(of path: String) async throws {
        let rules = service.guardRules
        let live = authorized
        var folder = ""
        for part in VaultPath.components(path).dropLast() {
            folder = VaultPath.join(folder, part)
            if let entry = try await service.store.lookup(folder) {
                guard entry.isDirectory else { throw DAVStore.Failure.conflict }
                continue
            }
            do {
                let place = VaultPath.join(folder, "x.md")
                try await service.store.makeFolder(folder, allowed: { live() && (try? rules.check(place)) != nil })
            } catch {
                // Made by somebody else in the meantime (405); anything else is a real failure.
                guard (error as? DAVStore.Failure) == .notAllowed else { throw error }
            }
        }
    }

    /// The rules of the write tools for a path, asked again inside the commit (a note can be locked, or its folder
    /// protected, by another client while the agent's change is being prepared).
    private func allowed(
        _ path: String, also extra: @escaping @Sendable () -> Bool = { true }
    ) -> @Sendable () -> Bool {
        let rules = service.guardRules
        let live = authorized
        return { live() && (try? rules.check(path)) != nil && extra() }
    }

    private func upload(_ path: String, _ data: Data, condition: DAVStore.Condition) async throws {
        let store = service.store
        let upload = try await store.beginUpload(path)
        do {
            try await store.append(upload, data, limit: data.count)
            _ = try await store.commit(upload, condition: condition, allowed: allowed(path))
        } catch {
            await store.abort(upload)
            throw error
        }
    }

    /// The note was locked between the check and the write: its text must not stay in the history.
    private func forgetIfLocked(_ path: String, _ version: String?) async {
        guard let version else { return }
        if (try? service.guardRules.check(path)) == nil {
            try? await service.agentHistory.forget(version: version)
        }
    }

    private func failed(_ path: String, _ error: Error, in report: inout ACPSyncReport) async {
        switch error as? DAVStore.Failure {
        case .preconditionFailed?, .conflict?:
            report.conflicts += 1
            await record(path, .conflict, "the vault changed meanwhile")
        case .forbidden?:
            report.refused += 1
            await record(path, .refused, "the path is not available to agents")
        default:
            report.failed += 1
            await record(path, .failed, "the change could not be applied")
            log("a change of an agent could not be applied: \(error)")
        }
    }

    private func record(_ path: String, _ outcome: WriteOutcome, _ summary: String, _ version: String? = nil) async {
        let entry = WriteAuditEntry(
            time: clock(), token: tokenName, tool: Self.tool, path: WriteAuditEntry.clean(path), outcome: outcome,
            summary: WriteAuditEntry.clean(summary), version: version)
        do {
            try await service.audit.append(entry)
        } catch {
            log("the audit log could not be written: \(error)")
        }
    }
}
