import Foundation
import VaultKit

enum StepResult {
    case done
    /// A condition failed or something changed meanwhile: look at both sides again and decide again.
    case retry
}

extension SyncEngine {
    static var maximumAttempts: Int { 5 }

    /// Runs one path; a failure that concerns only this path is recorded and the run goes on.
    func processGuarded(_ path: String) async throws {
        do {
            try await process(path)
        } catch let error as SyncAdapterError {
            if error.abortsRun { throw error }
            if JournalPaths.isMark(path) { return noteUnsynchronizedMark(path, error) }
            report.failed.append(.init(path: path, message: "\(error)"))
        } catch is CancellationError {
            throw CancellationError()
        } catch VaultError.notDownloaded {
            await local.requestDownload(localName(path))
            report.deferred.append(path)
        } catch {
            report.failed.append(.init(path: path, message: "\(error)"))
        }
    }

    func process(_ path: String) async throws {
        for attempt in 0..<Self.maximumAttempts {
            let fresh = attempt > 0
            let (localState, localInfo) = try await self.localState(path, fresh: fresh)
            var remote = fresh ? try await freshRemote(path) : initialRemote(path)
            try await settleSentContent(path, local: localState, remote: remote)
            var stillRacy = false
            if let verified = try await verifyRacyRemote(path, remote: remote) {
                remote = verified.remote
                stillRacy = verified.stillRacy
            }
            let decision = decideSync(base: state.entries[path], local: localState, remote: remote)
            // It may be a rename whose new name is not downloaded yet: wait and compare the content.
            if decision == .deleteRemote && mayBeRenamedToNotDownloaded(path) {
                report.deferred.append(path)
                return
            }
            if stillRacy && (decision == .upload || decision == .deleteRemote) {
                // The remote file was written so recently that another write of the same size could still get the
                // same version. Writing over it now could destroy that write: wait until the time tick is over.
                report.deferred.append(path)
                return
            }
            // A deletion never removes a key file, on either side: retired pairs must stay (docs/16). The base is
            // forgotten, and the next round brings the file back (down from the server, or up from here).
            if LockStatePaths.isKeyFile(path), decision == .deleteLocal || decision == .deleteRemote {
                state.entries[path] = nil
                continue
            }
            let result: StepResult
            switch decision {
            case .nothing:
                return
            case .forget:
                state.entries[path] = nil
                state.sending[path] = nil
                try await countOperation()
                return
            case .upload:
                result = try await upload(path, info: localInfo, remote: remote)
            case .download:
                result = try await download(path, localState: localState)
            case .adoptBase:
                result = try await adopt(path, localState: localState, info: localInfo, remote: remote)
            case .compareContent, .conflict:
                result = try await compareAndResolve(path, localState: localState, info: localInfo, remote: remote)
            case .deleteRemote:
                result = try await deleteRemote(path, remote: remote)
            case .deleteLocal:
                result = try await deleteLocal(path, localState: localState)
            }
            if result == .done { return }
        }
        report.deferred.append(path)
    }

    /// The run goes on and counts as finished. A change of the server that was not taken keeps the change token, or
    /// no later listing would name it again.
    private func noteUnsynchronizedMark(_ path: String, _ error: SyncAdapterError) {
        report.journalFailures.append(.init(path: path, message: "\(error)"))
        state.sending[path] = nil
        if initialRemote(path) != .absent {
            remoteScopeNarrowed = true
        } else if case .rejected = error {
            report.journalsRefused = true
        }
    }

    /// A snippet that breaks the limits of the app (docs/14) is neither uploaded nor applied: the path is reported as
    /// skipped and both sides stay as they are.
    private func skipUnacceptable(_ path: String) -> StepResult {
        if !report.skipped.contains(path) { report.skipped.append(path) }
        return .done
    }

    // MARK: Racy remote versions

    /// A remote file whose version was recorded while another write could still collide with it (same size, same
    /// time tick, so the same ETag) is checked by content before the version is trusted. Returns the remote state
    /// with the real hash, or `nil` when nothing needs checking. Once the file is old enough, the entry is cleared.
    func verifyRacyRemote(
        _ path: String, remote: RemoteState
    ) async throws -> (remote: RemoteState, stillRacy: Bool)? {
        guard let base = state.entries[path], base.remoteRacy, case .present(let version, nil) = remote,
            RemoteVersion.same(version, base.remoteVersion)
        else { return nil }
        let file: RemoteFile
        do { file = try await readWhole(path) } catch SyncAdapterError.notFound { return nil }
        let hash = ContentHash.sha256Hex(file.data)
        remoteRacy[path] = file.info.isRacy
        let settled = !file.info.isRacy && clock() - base.recordedAt >= options.racyWindow
        if hash == base.hash && settled { state.entries[path]?.remoteRacy = false }
        return (.present(version: file.info.version, hash: hash), !settled)
    }

    // MARK: Upload

    private func upload(_ path: String, info: LocalFileInfo?, remote: RemoteState) async throws -> StepResult {
        guard let info else { return .retry }
        let data: Data
        do { data = try await local.read(localName(path)) } catch { return .retry }
        // A snippet the app would not load (not UTF-8) stays where it is, like an oversized file.
        if SnippetPaths.isSnippet(path), !SnippetPaths.isAcceptable(data) { return skipUnacceptable(path) }
        let condition: WriteCondition
        switch remote {
        case .absent: condition = .createOnly
        case .present(let version, _): condition = .matches(version: version)
        }
        if !adapter.capabilities.contains(.conditionalWrite) {
            // The server cannot refuse a stale write, so look first (the window until the write remains).
            guard try await remoteMatches(path, expected: remote) else { return .retry }
        }
        let hash = ContentHash.sha256Hex(data)
        try await noteSending(path, data: data, hash: hash)
        let written: RemoteFileInfo
        do {
            written = try await adapter.write(path, data: data, condition: condition)
        } catch SyncAdapterError.preconditionFailed {
            return .retry
        }
        // A version that did not change although the content did cannot tell the next change apart either.
        var collided = false
        if case .matches(let previous) = condition { collided = RemoteVersion.same(written.version, previous) }
        try await record(
            path, data: data, hash: hash, modified: info.modified, remoteVersion: written.version,
            remoteRacy: written.isRacy || collided)
        localHashes[path] = hash
        report.uploaded.append(path)
        return .done
    }

    /// Best effort check for servers without conditional writes: the remote file is still the one we decided on.
    func remoteMatches(_ path: String, expected: RemoteState) async throws -> Bool {
        let current = try await adapter.stat(path)
        switch (expected, current) {
        case (.absent, nil): return true
        case (.present(let version, _), let info?): return RemoteVersion.same(info.version, version)
        default: return false
        }
    }

    // MARK: Download

    private func download(_ path: String, localState: LocalState) async throws -> StepResult {
        let file: RemoteFile
        do { file = try await readWhole(path) } catch SyncAdapterError.notFound { return .retry }
        guard file.info.size <= options.sizeLimit(for: path) else { return .retry }
        if SnippetPaths.isSnippet(path), !SnippetPaths.isAcceptable(file.data) { return skipUnacceptable(path) }
        let expected: String?
        switch localState {
        case .absent:
            expected = nil
        case .present(let hash):
            guard let old = try? await local.read(localName(path)), ContentHash.sha256Hex(old) == hash else {
                return .retry
            }
            // The lock state and the marks are no content of the user: their old versions are not kept anywhere.
            if !SyncedMetadata.isConfiguration(path) {
                try await history.preserve(path: path, data: old, reason: .replacedByRemote)
            }
            expected = hash
        }
        let edited = try await downloadTime(path, server: file.info.modified)
        guard try await local.write(file.data, to: localName(path), expectedHash: expected, modified: edited) else {
            return .retry
        }
        let hash = ContentHash.sha256Hex(file.data)
        // The metadata recorded with the hash must belong to the downloaded bytes: sample it, read the file back
        // and sample it again. A save between the write and the sampling (or during the read) shows as different
        // content or moved metadata, and then the base gets a time no scan can match, so the next run hashes the
        // file instead of trusting the downloaded content for the user's edit.
        let before = try await local.stat(localName(path))
        // The base is as old as this sample: whatever happens during the read-back must not make it look older.
        let sampledAt = clock()
        let onDisk = try? await local.read(localName(path))
        let after = try await local.stat(localName(path))
        let verified = before != nil && before == after && onDisk.map { ContentHash.sha256Hex($0) == hash } == true
        try await record(
            path, data: file.data, hash: hash, modified: verified ? before?.modified ?? clock() : Self.untrustedTime,
            remoteVersion: file.info.version, remoteRacy: file.info.isRacy, recordedAt: sampledAt)
        localInfos[path] = after
        localHashes[path] = verified ? hash : nil
        report.downloaded.append(path)
        // A file that was replaced is recorded at once: an app that ends before the next save would take the old
        // record for an edit of this device, and another edit of the same line meanwhile for a conflict. New files
        // need no such hurry (the next run finds the same content on both sides), so a first download saves no more.
        if expected != nil { try await storage.saveState(state) }
        return .done
    }

    /// The time a downloaded file takes: the time of the server, the nearest known to the time of the edit. `nil`
    /// leaves the time of the download. The index and the scan of this engine tell a changed file by its size and time,
    /// so the time of the server is taken only when it is clearly later than the one the file or its base has, and not
    /// fresh or in the future: a new version can then never carry the time of the one before.
    private func downloadTime(_ path: String, server: Double?) async throws -> Double? {
        guard let server, clock() - server > 60 else { return nil }
        let present = try await local.stat(localName(path))?.modified ?? 0
        return server > max(present, state.entries[path]?.modified ?? 0) + 1 ? server : nil
    }

    // MARK: Same content on both sides

    private func adopt(
        _ path: String, localState: LocalState, info: LocalFileInfo?, remote: RemoteState
    ) async throws -> StepResult {
        guard case .present(let hash) = localState, case .present(let version, _) = remote, let info else {
            return .retry
        }
        guard let data = try? await local.read(localName(path)), ContentHash.sha256Hex(data) == hash else {
            return .retry
        }
        try await record(
            path, data: data, hash: hash, modified: info.modified, remoteVersion: version,
            remoteRacy: remoteRacy[path] ?? false)
        return .done
    }

    // MARK: Deletions

    private func deleteRemote(_ path: String, remote: RemoteState) async throws -> StepResult {
        guard case .present(let version, _) = remote else { return .retry }
        if !adapter.capabilities.contains(.conditionalWrite) {
            guard try await remoteMatches(path, expected: remote) else { return .retry }
        }
        do {
            try await adapter.delete(path, ifVersion: version)
        } catch SyncAdapterError.preconditionFailed {
            return .retry
        }
        state.entries[path] = nil
        try await countOperation()
        report.deletedRemote.append(path)
        return .done
    }

    private func deleteLocal(_ path: String, localState: LocalState) async throws -> StepResult {
        guard case .present(let hash) = localState else { return .retry }
        guard let data = try? await local.read(localName(path)), ContentHash.sha256Hex(data) == hash else {
            return .retry
        }
        let isConfiguration = SyncedMetadata.isConfiguration(path)
        if !isConfiguration { try await history.preserve(path: path, data: data, reason: .deletedByRemote) }
        // The history may take a while: a save in the meantime is a change, and a change beats a deletion.
        guard let again = try? await local.read(localName(path)), ContentHash.sha256Hex(again) == hash else {
            return .retry
        }
        do {
            // Configuration goes nowhere (no trash): a removed marker, journal file or mark is no note.
            let name = localName(path)
            if isConfiguration { try await local.erase(name) } else { try await local.trash(name) }
        } catch {
            if try await local.stat(localName(path)) == nil { return .retry }  // it vanished meanwhile
            throw error
        }
        state.entries[path] = nil
        localInfos[path] = nil
        localHashes[path] = nil
        try await countOperation()
        report.deletedLocal.append(path)
        return .done
    }

    // MARK: Conflicts

    /// Both sides changed (or both sides are new) and the content is not known to be equal: look at the remote
    /// content, then adopt it when equal, merge text, or keep the local file and save the remote one as a copy.
    private func compareAndResolve(
        _ path: String, localState: LocalState, info: LocalFileInfo?, remote: RemoteState
    ) async throws -> StepResult {
        guard case .present(let localHash) = localState, case .present = remote, let info else { return .retry }
        let file: RemoteFile
        do { file = try await readWhole(path) } catch SyncAdapterError.notFound { return .retry }
        guard file.info.size <= options.sizeLimit(for: path) else { return .retry }
        if SnippetPaths.isSnippet(path), !SnippetPaths.isAcceptable(file.data) { return skipUnacceptable(path) }
        let remoteHash = ContentHash.sha256Hex(file.data)
        guard let localData = try? await local.read(localName(path)), ContentHash.sha256Hex(localData) == localHash
        else {
            return .retry
        }
        if remoteHash == localHash {
            try await record(
                path, data: localData, hash: localHash, modified: info.modified, remoteVersion: file.info.version,
                remoteRacy: file.info.isRacy)
            return .done
        }
        // Two changes of one mark become the more careful of the two (ADR 0015).
        if JournalPaths.isMark(path), let merged = JournalStore.merged(localData, file.data) {
            if merged != localData {
                guard try await local.write(merged, to: localName(path), expectedHash: localHash) else { return .retry }
                localInfos[path] = try await local.stat(localName(path))
                localHashes[path] = nil
            }
            try await adoptRemoteAsBase(path, file: file, hash: remoteHash)
            report.merged.append(path)
            return .retry
        }
        // The lock state is never merged and never copied (a copy of a key file would be a stray key): the version
        // on the server stands, as a password changed on two devices leaves the second one with the first one's file.
        // A mark that cannot be understood is not copied either.
        if SyncedMetadata.isConfiguration(path) {
            return try await takeRemoteLockState(path, file: file, hash: remoteHash, replacing: localHash)
        }
        if let merged = try await mergedText(path, local: localData, remote: file.data) {
            if merged != localData {
                try await history.preserve(path: path, data: localData, reason: .replacedByMerge)
                guard try await local.write(merged, to: localName(path), expectedHash: localHash) else { return .retry }
                localInfos[path] = try await local.stat(localName(path))
                localHashes[path] = nil
            }
            try await adoptRemoteAsBase(path, file: file, hash: remoteHash)
            report.merged.append(path)
            return .retry  // the merge result differs from the base, the next round uploads it
        }
        let copyPath = try await saveConflictCopy(of: path, data: file.data)
        // The three versions stay available for the conflict window; the history gets both as well.
        try await storage.saveBaseContent(localData, hash: localHash)
        try await storage.saveBaseContent(file.data, hash: remoteHash)
        try await history.preserve(path: path, data: localData, reason: .conflictLocal)
        try await history.preserve(path: path, data: file.data, reason: .conflictRemote)
        state.conflicts.append(
            SyncConflict(
                id: UUID().uuidString.lowercased(), path: path, copyPath: copyPath,
                baseHash: state.entries[path]?.hash, localHash: localHash, remoteHash: remoteHash,
                createdAt: clock(), device: options.deviceName))
        try await adoptRemoteAsBase(path, file: file, hash: remoteHash)
        report.conflicts.append(.init(path: path, copyPath: copyPath))
        return .retry  // the local version stays: the next round uploads it over the remote one
    }

    /// Replaces the local file of the lock state with the one on the server (nothing goes to the history).
    private func takeRemoteLockState(
        _ path: String, file: RemoteFile, hash: String, replacing localHash: String
    ) async throws -> StepResult {
        let wasReplaced = state.lockKeyReplaced
        if LockStatePaths.isKeyFile(path) { try await noteLockKeyReplaced() }
        guard try await local.write(file.data, to: localName(path), expectedHash: localHash) else {
            state.lockKeyReplaced = wasReplaced
            return .retry
        }
        try await record(
            path, data: file.data, hash: hash, modified: Self.untrustedTime, remoteVersion: file.info.version,
            remoteRacy: file.info.isRacy)
        localInfos[path] = try await local.stat(localName(path))
        localHashes[path] = nil
        report.downloaded.append(path)
        return .done
    }

    /// Records the remote version as the base. The size and time of the entry are made unmatchable, so the local
    /// file (which is different) is always hashed.
    private func adoptRemoteAsBase(_ path: String, file: RemoteFile, hash: String) async throws {
        // The content of a base is what the next three-way merge starts from: without it, a run interrupted before
        // the merged file is uploaded could not merge again.
        if Self.isMergeable(path) { try await storage.saveBaseContent(file.data, hash: hash) }
        state.sending[path] = nil
        state.entries[path] = SyncBaseEntry(
            hash: hash, size: Int64(file.data.count), modified: -1, remoteVersion: file.info.version,
            recordedAt: clock(), remoteRacy: file.info.isRacy)
    }

    private func mergedText(_ path: String, local: Data, remote: Data) async throws -> Data? {
        guard Self.isMergeable(path), let base = state.entries[path] else {
            return try await mergedNewNote(path, local: local, remote: remote)  // no common base
        }
        guard let baseData = try await storage.baseContent(hash: base.hash),
            String(data: baseData, encoding: .utf8) != nil, String(data: local, encoding: .utf8) != nil,
            String(data: remote, encoding: .utf8) != nil
        else { return nil }
        guard case .merged(let merged) = Diff3.merge(base: baseData, local: local, remote: remote) else { return nil }
        return merged
    }

    /// Writes `data` to a new file next to `path` named `name (conflict Device 2026-12-10 1530).ext`; the
    /// word follows the language of the app.
    private func saveConflictCopy(of path: String, data: Data) async throws -> String {
        for counter in 1...1000 {
            let candidate = conflictCopyName(for: path, counter: counter)
            guard remoteView.entries[candidate] == nil, state.entries[candidate] == nil else { continue }
            if try await local.write(data, to: candidate, expectedHash: nil) {
                localInfos[candidate] = try await local.stat(candidate)
                order.append(candidate)
                return candidate
            }
        }
        throw SyncAdapterError.alreadyExists(path)
    }

    func conflictCopyName(for path: String, counter: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = options.timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: clock()))
        var device = options.deviceName.map { "/:\\".contains($0) || $0.isNewline ? "-" : String($0) }.joined()
        device = device.trimmingCharacters(in: .whitespaces)
        if device.isEmpty { device = "device" }
        let suffix = counter > 1 ? " \(counter)" : ""
        let label = " (\(options.language.conflictWord) \(device) \(stamp)\(suffix))"
        let parent = VaultPath.parent(of: path)
        var name = VaultPath.name(of: path)
        // An encrypted file keeps what it is: `Note.md.n62lock` stays a locked note with `.md.n62lock` at its end.
        let isLocked = name.lowercased().hasSuffix(Vault.lockedSuffix) && name.count > Vault.lockedSuffix.count
        let locked = isLocked ? String(name.suffix(Vault.lockedSuffix.count)) : ""
        name.removeLast(locked.count)
        var stem = name
        var ext = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            stem = String(name[..<dot])
            ext = String(name[dot...])
        }
        return VaultPath.join(parent, stem + label + ext + locked)
    }
}
