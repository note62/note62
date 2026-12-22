import Foundation

/// Files whose content is not on this device (iCloud Drive and other providers, docs/06): a run decides nothing about
/// them. It asks the system to download only those it needs to go on.
extension SyncEngine {
    /// Asks for the files the server changed or deleted since the last synchronization, and for new ones that may be a
    /// synchronized file under a new name. The paths are deferred, so the change token stays. A file that is new here
    /// only is not asked for: it is uploaded once it is downloaded.
    func requestNeededDownloads() async {
        let vanished = state.entries.filter { localInfos[$0.key] == nil && notDownloaded[$0.key] == nil }
        for (path, size) in notDownloaded.sorted(by: { $0.key < $1.key }) {
            let base = state.entries[path]
            let changed: Bool
            switch initialRemote(path) {
            case .present(let version, _):
                changed = base.map { !RemoteVersion.same(version, $0.remoteVersion) } ?? true
            case .absent:
                changed = base != nil || vanished.values.contains { size < 0 || $0.size == size }
            }
            guard changed else { continue }
            await local.requestDownload(path)
            report.deferred.append(path)
        }
    }

    /// Whether a file that is new here, not downloaded and of the same size (or of unknown size) may be `path` renamed.
    func mayBeRenamedToNotDownloaded(_ path: String) -> Bool {
        guard let base = state.entries[path] else { return false }
        return notDownloaded.contains { other, size in
            state.entries[other] == nil && (size < 0 || size == base.size)
        }
    }
}
