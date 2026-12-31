import Foundation
import IndexKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A failure that is not a mistake of the caller but a clash: somebody changed the note meanwhile.
struct WriteConflict: Error {
    var message: String
}

/// What one tool call did, for the answer and for the audit log.
struct WriteDone {
    var outcome: WriteOutcome
    var path: String
    var destination: String?
    var summary: String
    var version: String?
    var proposal: String?
    /// The new path of a proposed move, or the place in the trash of a deleted item; for the audit log only.
    var proposedDestination: String?
    var bytes: Int?
    var extra: [String: JSONValue] = [:]

    var output: ToolOutput {
        var result: [String: JSONValue] = [
            "path": .string(destination ?? path), "outcome": .string(outcome.rawValue), "summary": .string(summary),
        ]
        if let bytes { result["bytes"] = .int(bytes) }
        if let version { result["version"] = .string(version) }
        if let proposal {
            result["proposal"] = .string(proposal)
            result["note"] = "Nothing was changed in the vault: the change waits as a proposal in the inbox."
        }
        if destination != nil { result["from"] = .string(path) }
        for (key, value) in extra { result[key] = value }
        return ToolOutput(.object(result))
    }
}

/// The change of a note that a tool wants: the new text, and what to tell about it.
struct NoteChange {
    var text: String
    var summary: String
    var extra: [String: JSONValue] = [:]
}

/// The engine of the write tools: validates, keeps the old content in the history, writes atomically through the
/// serializer of the host, and logs. A tool only says what the new text of a note is; everything that makes a write
/// safe happens here, in the same order for every tool:
///
/// 1. the audit log must be writable (otherwise nothing is changed),
/// 2. the path is checked (``WritePolicy``),
/// 3. the old content goes to the history (otherwise nothing is changed),
/// 4. the file is replaced only if it still has the content the change was made from (`replaceNote(ifUnchangedFrom:)`),
///    inside the serializer of the host, so a sync client cannot write at the same moment. When it changed, the
///    change is made again from the new content (an append or an edit whose text is still there) a few times, and
///    then the call fails: a change of somebody else is never overwritten,
/// 5. the audit log gets one line.
struct NoteWriter: Sendable {
    let configuration: NoteWriteConfiguration
    let actor: WriteActor
    let access: NoteAccess
    let policy: WritePolicy
    var vault: Vault { configuration.notes.vault }

    init(_ configuration: NoteWriteConfiguration, actor: WriteActor) {
        self.configuration = configuration
        self.actor = actor
        access = NoteAccess(configuration: configuration.notes)
        policy = WritePolicy(
            access: access, vault: configuration.notes.vault, maxDepth: configuration.maxDepth,
            changing: configuration.changing)
    }

    // MARK: Audit around a call

    /// Runs one tool call, argument checks included: the audit log is checked first and the call is logged whatever
    /// it did, so a refusal (a bad path, a text over the limit, an unknown id) is in the log too. The path in the
    /// entry of a refusal is the one the caller gave (cut and cleaned), never any text of a note.
    func call(
        tool: String, _ arguments: ToolArguments, pathKey: String = "path", destinationKey: String? = nil,
        _ body: () async throws -> WriteDone
    ) async throws -> ToolOutput {
        let path = (try? arguments.string(pathKey)) ?? nil
        let destination = destinationKey.flatMap { (try? arguments.string($0)) ?? nil }
        let now = configuration.notes.clock()
        let decision = await configuration.limiter.decide(
            actor.name, limit: configuration.writesPerMinute, now: now)
        if case .allowed(let flush) = decision, let flush {
            await record(tool, path, destination, .refused, "rate limit: \(flush) more call(s) were refused")
        }
        if case .refused(let logCount) = decision {
            let message =
                "Too many changes in a minute (the limit is \(configuration.writesPerMinute)). Wait a moment and try again."
            // Logged once a minute with the number of refusals, not once for each of them.
            if let logCount {
                await record(tool, path, destination, .refused, "rate limit: \(logCount) call(s) refused")
            }
            throw ToolError(message)
        }
        return try await configuration.gate.exclusively {
            try await loggedNow(tool: tool, path: path, destination: destination, body)
        }
    }

    private func loggedNow(
        tool: String, path: String?, destination: String?, _ body: () async throws -> WriteDone
    ) async throws -> ToolOutput {
        do {
            try await configuration.audit.prepare()
        } catch {
            configuration.log("audit log is not writable: \(error)")
            throw ToolError("Writing is not available now: the audit log cannot be written. Nothing was changed.")
        }
        let done: WriteDone
        do {
            done = try await body()
        } catch let error as ToolError {
            await record(tool, path, destination, .refused, error.message)
            throw error
        } catch let conflict as WriteConflict {
            await record(tool, path, destination, .conflict, conflict.message)
            throw ToolError(conflict.message)
        } catch is CancellationError {
            await record(tool, path, destination, .failed, "cancelled")
            throw CancellationError()
        } catch {
            configuration.log("\(tool) failed: \(error)")
            await record(tool, path, destination, .failed, "internal error")
            throw ToolError("The change could not be made because of an internal error.")
        }
        do {
            try await configuration.audit.append(entry(tool, done))
        } catch {
            configuration.log("audit log write failed after \(tool): \(error)")
            throw ToolError(
                "The change was made, but the audit log could not be written. Tell the owner of the server.")
        }
        return done.output
    }

    private func entry(_ tool: String, _ done: WriteDone) -> WriteAuditEntry {
        WriteAuditEntry(
            time: configuration.notes.clock(), token: actor.name, tool: tool, path: done.path,
            destination: done.destination ?? done.proposedDestination, outcome: done.outcome,
            summary: WriteAuditEntry.clean(done.summary),
            version: done.version, proposal: done.proposal)
    }

    /// Best effort: a refusal is logged, but a log that cannot be written must not hide the real answer.
    private func record(
        _ tool: String, _ path: String?, _ destination: String?, _ outcome: WriteOutcome, _ summary: String
    ) async {
        let entry = WriteAuditEntry(
            time: configuration.notes.clock(), token: actor.name, tool: tool, path: path.map(WriteAuditEntry.clean),
            destination: destination.map(WriteAuditEntry.clean), outcome: outcome,
            summary: WriteAuditEntry.clean(summary))
        do {
            try await configuration.audit.append(entry)
        } catch {
            configuration.log("audit log write failed for \(tool): \(error)")
        }
    }

    // MARK: Reading

    func read(_ path: String) throws -> String {
        let notFound = ToolError("Note not found: \(path)")
        do {
            let text = try vault.readNote(at: path, maxBytes: configuration.notes.maxFileBytes)
            if WritePolicy.looksLocked(text) { throw ToolError(lockedMessage) }
            return text
        } catch let error as ToolError {
            throw error
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw notFound
        } catch VaultError.fileTooLarge {
            throw ToolError(
                "The note is larger than \(configuration.notes.maxFileBytes) bytes and is not changed by agents.")
        } catch VaultError.notUTF8 {
            throw ToolError("The note is not valid UTF-8 text.")
        } catch {
            throw ToolError("The note cannot be read.")
        }
    }

    // MARK: Changing an existing note

    /// Replaces the text of an existing note with what `change` makes of it. `change` runs again on the new text when
    /// the note changed meanwhile, so it must be a pure function of its input.
    func modify(
        tool: String, path: String, protecting: [String] = [], change: (String) throws -> NoteChange?
    ) async throws -> WriteDone {
        try policy.existing(path)
        for _ in 0..<configuration.maxAttempts {
            let current = try read(path)
            // A BOM is not part of the text the tools see; it is put back, and kept in the history.
            let prefix = hasBOM(path) ? "\u{FEFF}" : ""
            guard var made = try change(current) else {
                return WriteDone(
                    outcome: .unchanged, path: path, summary: "The note already has this content.",
                    bytes: current.utf8.count)
            }
            let changed = made.text
            made.text = stableID(of: changed, replacing: current, at: path)
            // A line the tool reports (1-based) moves past the lines the ID added.
            if made.text != changed, let next = made.extra["nextLine"]?.intValue {
                made.extra["nextLine"] = .int(StableNoteID.line(next - 1, of: changed, in: made.text) + 1)
            }
            guard made.text != current else {
                return WriteDone(
                    outcome: .unchanged, path: path, summary: "The note already has this content.",
                    bytes: current.utf8.count)
            }
            try policy.checkText(made.text, limit: configuration.notes.maxFileBytes)
            if actor.proposalsOnly {
                return try await propose(tool: tool, path: path, old: current, new: made.text, summary: made.summary)
            }
            let version = try await keep(
                Data((prefix + current).utf8), of: path, tool: tool, protecting: protecting,
                otherwise: "the note was not changed")
            try Task.checkCancellation()
            let vault = vault
            let text = prefix + made.text
            do {
                try await configuration.serializer.exclusively {
                    try vault.replaceNote(text, at: path, ifUnchangedFrom: current)
                }
            } catch VaultError.conflict {
                continue
            } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
                throw ToolError("Note not found: \(path)")
            } catch let error as VaultError {
                throw Self.describe(error)
            }
            return WriteDone(
                outcome: .applied, path: path, summary: made.summary, version: version, bytes: text.utf8.count,
                extra: made.extra)
        }
        throw WriteConflict(
            message:
                "The note was changed by someone else while it was being edited. Nothing was overwritten: "
                + "read the note again and repeat the change.")
    }

    /// Keeps the text a write is about to replace as a version of the note, before anything changes. Every tool keeps
    /// versions only here: nothing of a note goes to the history once its locking has begun, and a locking that begins
    /// meanwhile waits for the version and forgets it (``NoteLockGate/writing(to:_:)``).
    func keep(
        _ data: Data, of path: String, tool: String, protecting: [String], otherwise: String
    ) async throws -> String? {
        let version: String?
        do {
            version = try await vault.lockGate.writing(to: path) {
                try policy.allowed(path)  // it may have been locked since it was read
                do {
                    return try await configuration.history.preserve(
                        path: path, data: data, tool: tool, client: actor.client, protecting: protecting)
                } catch {
                    configuration.log("history failed for \(tool): \(error)")
                    throw ToolError("The version history is not available, so \(otherwise).")
                }
            }
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        try await recheck(path, saved: version)
        return version
    }

    /// The owner may have locked the note while its text was being kept: then the plain copy must not stay. Only a
    /// clear "locked" or "protected" forgets all the versions of the note; when the check itself fails (a folder that
    /// cannot be read) only the version just saved goes, and the write does not happen either way.
    private func recheck(_ path: String, saved version: String?) async throws {
        do {
            try policy.allowed(path)
        } catch let error as ToolError {
            do {
                if error.message == lockedMessage || error.message == WritePolicy.protectedMessage {
                    try await configuration.history.forget(path: path)
                } else if let version {
                    try await configuration.history.forget(version: version)
                }
            } catch {
                configuration.log("history of \(path) could not be cleaned: \(error)")
            }
            throw error
        }
    }

    // MARK: Creating

    func create(tool: String, path: String, text: String, summary: String) async throws -> WriteDone {
        try policy.allowed(path)
        let text = stableID(of: text, replacing: nil, at: path)
        try policy.checkText(text, limit: configuration.notes.maxFileBytes)
        if try exists(path) {
            throw ToolError("A note with this path already exists. Use append_to_note or edit_note to change it.")
        }
        if actor.proposalsOnly {
            return try await propose(tool: tool, path: path, old: "", new: text, summary: summary)
        }
        try Task.checkCancellation()
        let vault = vault
        let policy = policy
        let data = Data(text.utf8)
        do {
            // The check for a locked note of this name is made inside the serializer, right before the file appears.
            try await configuration.serializer.exclusively {
                try policy.allowed(path)
                try vault.createFile(data, at: path)
            }
        } catch VaultError.alreadyExists {
            throw ToolError("A note with this path already exists. Use append_to_note or edit_note to change it.")
        } catch let error as VaultError {
            throw Self.describe(error)
        }
        return WriteDone(outcome: .applied, path: path, summary: summary, bytes: data.count)
    }

    /// `text` with the stable ID it is written with: the ID of the note it replaces when `text` has none (an agent never
    /// drops it); where the host assigns IDs (``NoteWriteConfiguration/assignsStableIDs``) a note still without one gets
    /// a random ID. An ID is never rewritten. Only notes (`.md`).
    func stableID(of text: String, replacing old: String?, at path: String) -> String {
        guard path.lowercased().hasSuffix(".md") else { return text }
        let kept = old.map { StableNoteID.keepingID(of: $0, in: text) } ?? text
        guard configuration.assignsStableIDs else { return kept }
        return StableNoteID.applying(UUID(), to: kept)
    }

    /// True when something is at the path, under any spelling of the names (case, Unicode form): two notes that
    /// differ only in that would become one on a volume that does not tell them apart.
    func exists(_ path: String) throws -> Bool {
        do {
            _ = try vault.url(for: path)
        } catch {
            throw ToolError("Invalid path.")
        }
        return try policy.entries(like: path).isEmpty == false
    }

    /// True when the file starts with a UTF-8 BOM (it does not follow a link).
    func hasBOM(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return (try? handle.read(upToCount: 3)).map { Array($0) == [0xEF, 0xBB, 0xBF] } ?? false
    }

    // MARK: Proposals

    /// Writes the change as a note into the inbox instead of making it (docs/13, "jen návrhy"). The proposal is
    /// created the same atomic way and never replaces another.
    func propose(
        tool: String, path: String, destination: String? = nil, old: String, new: String, summary: String,
        showsDiff: Bool = true
    ) async throws -> WriteDone {
        let inbox = vault.existingSpelling(of: vault.folder(for: .inbox) ?? configuration.inboxFolder)
        try policy.allowed(inbox + "/x.md")
        let now = configuration.notes.clock()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = configuration.notes.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let stamp = String(
            format: "%04d-%02d-%02d %02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0)
        let proposal = ProposalNote(
            token: actor.name, tool: tool, target: path, destination: destination, created: now,
            summary: WriteAuditEntry.clean(summary),
            diff: showsDiff ? TextDiff.unified(old: old, new: new) : nil)
        let data = Data(proposal.text.utf8)
        guard data.count <= configuration.notes.maxFileBytes else {
            throw ToolError("The proposal would be too large.")
        }
        try checkPendingProposals(in: inbox, adding: data.count)
        // A note loses `.md`; a folder keeps its name.
        let last = VaultPath.name(of: path)
        let name = (NoteAccess.isNote(last) ? String(last.dropLast(3)) : last).replacingOccurrences(of: "/", with: "-")
        let base = Self.truncated(name.precomposedStringWithCanonicalMapping, bytes: 200)
        let vault = vault
        for counter in 1...50 {
            let suffix = counter == 1 ? "" : " \(counter)"
            let name = "Proposal \(stamp) \(tool) \(base)\(suffix).md"
            let target = VaultPath.join(inbox, name)
            do {
                try await configuration.serializer.exclusively { try vault.createFile(data, at: target) }
                return WriteDone(
                    outcome: .proposed, path: path, destination: nil, summary: summary, proposal: target,
                    proposedDestination: destination, bytes: nil)
            } catch VaultError.alreadyExists {
                continue
            } catch let error as VaultError {
                throw Self.describe(error)
            }
        }
        throw ToolError("The proposal could not be saved (no free name).")
    }

    /// `text` cut to at most `bytes` bytes of UTF-8, at a character boundary.
    static func truncated(_ text: String, bytes: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > bytes { break }
            result.append(character)
            used += size
        }
        return result
    }

    /// A token may leave only so many proposals in the inbox, of so many bytes together, until the owner deals with
    /// them (applies or deletes the notes): otherwise a token could fill the vault and every sync client with them.
    private func checkPendingProposals(in inbox: String, adding bytes: Int) throws {
        let folder: URL
        let names: [String]
        do {
            folder = try vault.url(for: inbox)
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            // No inbox yet: nothing is waiting. An inbox that cannot be read is not that: the quota cannot be checked.
            if isMissing(error) { return }
            throw ToolError("The inbox cannot be read, so no proposal can be saved now.")
        }
        let own = "token: " + ProposalNote.quoted(actor.name)
        var count = 0
        var total = bytes
        for name in names where name.hasPrefix("Proposal ") && name.hasSuffix(".md") {
            guard let (head, size) = Self.readHead(folder.appendingPathComponent(name)) else { continue }
            let lines = head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard lines.contains(own), lines.contains("status: pending") else { continue }
            count += 1
            total += size
        }
        if count >= configuration.maxPendingProposals || total > configuration.maxPendingProposalBytes {
            throw ToolError(
                "Too many proposals of this token are waiting in \(inbox) (\(count)). The owner has to apply or "
                    + "delete some of them before you propose more.")
        }
    }

    /// The first bytes and the size of a regular file; nil for anything else. A link or a pipe put in the inbox is
    /// neither followed nor waited for.
    static func readHead(_ url: URL) -> (String, Int)? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
            let data = try? handle.read(upToCount: 2048)
        else { return nil }
        // The cut may fall inside a multi-byte character: drop the broken tail, so that the complete frontmatter
        // before it is still read and the proposal counts towards the quota.
        var head = data
        var text = String(bytes: head, encoding: .utf8)
        while text == nil, data.count - head.count < 3, !head.isEmpty {
            head = head.dropLast()
            text = String(bytes: head, encoding: .utf8)
        }
        return (text ?? "", Int(info.st_size))
    }

    /// What a failure of the vault means to the caller: never a path of the server, never the text of the system.
    static func describe(_ error: VaultError) -> ToolError {
        switch error {
        case .alreadyExists: ToolError("Something with this name already exists.")
        case .notFound: ToolError("Not found.")
        case .invalidPath, .symbolicLink: ToolError(WritePolicy.unavailable)
        case .conflict: ToolError("The note was changed by someone else. Nothing was overwritten.")
        case .fileTooLarge: ToolError("The note is too large.")
        case .notUTF8: ToolError("The note is not valid UTF-8 text.")
        case .noteBeingLocked: ToolError("The note is being locked right now. Nothing was changed.")
        case .journalMarksUnavailable:
            ToolError("The settings of a journal cannot be read or saved now. Nothing was moved.")
        default: ToolError("The vault could not be written.")
        }
    }
}
