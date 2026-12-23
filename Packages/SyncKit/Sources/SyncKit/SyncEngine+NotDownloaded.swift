import Foundation

/// Files whose content is not on this device (iCloud Drive and other providers, docs/06): a run decides nothing about
/// them. It asks the system to download only those it needs to go on.
extension SyncEngine {
    /// Asks for the files the server changed or deleted since the last synchronization, and for new ones that may be a
    /// synchronized file under a new name. The paths are deferred, so the change token stays. A file that is new here
    /// only is not asked for: it is uploaded once it is downloaded.
    func requestNeededDownloads() async throws {
        let vanished = Set(
            state.entries.filter { localInfos[$0.key] == nil && notDownloaded[$0.key] == nil }.map(\.value.size))
        newNotDownloadedSizes = Set(notDownloaded.filter { state.entries[$0.key] == nil }.map(\.value))
        for (path, size) in notDownloaded.sorted(by: { $0.key < $1.key }) {
            let base = state.entries[path]
            let changed: Bool
            switch initialRemote(path) {
            case .present:
                changed = try await differs(path, from: base)
            case .absent:
                changed = base != nil || (size < 0 ? !vanished.isEmpty : vanished.contains(size))
            }
            if changed || base == nil || base.map({ changedHere(path, size: size, since: $0) }) == true {
                report.notDownloaded.append(path)
            }
            guard changed else { continue }
            await local.requestDownload(path)
            report.deferred.append(path)
        }
    }

    /// Whether the metadata of a file without content shows that it is not the one of `base`. Without a size (an
    /// iCloud placeholder) there is no evidence, and the file counts as in sync.
    private func changedHere(_ path: String, size: Int64, since base: SyncBaseEntry) -> Bool {
        guard size >= 0 else { return false }
        if base.size >= 0 && size != base.size { return true }
        // A second of slack: a provider may keep the time less precisely than the file system did.
        guard base.modified >= 0, let modified = notDownloadedTimes[path] else { return false }
        return abs(modified - base.modified) > 1
    }

    /// Whether the server holds other content of `path` than `base`. A racy version that did not change says nothing:
    /// the content on the server is compared.
    private func differs(_ path: String, from base: SyncBaseEntry?) async throws -> Bool {
        guard let base, case .present(let version, var hash) = initialRemote(path),
            RemoteVersion.same(version, base.remoteVersion)
        else { return true }
        if base.remoteRacy && hash == nil {
            do {
                guard let checked = try await verifyRacyRemote(path, remote: initialRemote(path)),
                    case .present(_, let found) = checked.remote
                else { return true }
                hash = found
            } catch let error as SyncAdapterError where !error.abortsRun {
                return true
            }
        }
        return base.remoteRacy && hash != base.hash
    }

    /// Whether a file that is new here, not downloaded and of the same size (or of unknown size) may be `path` renamed.
    func mayBeRenamedToNotDownloaded(_ path: String) -> Bool {
        guard let base = state.entries[path] else { return false }
        return newNotDownloadedSizes.contains(-1) || newNotDownloadedSizes.contains(base.size)
    }
}
