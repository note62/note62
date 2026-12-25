import Foundation
import VaultKit

/// Answers of a server that look like a change although they are not one (`docs/06-sync.md`, "Vadné odpovědi
/// serveru"): nothing is written and nothing is deleted because of them.
extension SyncEngine {
    /// Reads `path` and refuses an answer that is not the whole file the listing shows (a proxy that answers with an
    /// empty body, a download that was cut). A file that was rewritten since the listing has another size too: it is
    /// taken when the server confirms the version and the size that came. A refused file is reported as failed and
    /// left for the next run.
    func readWhole(_ path: String) async throws -> RemoteFile {
        let file = try await adapter.read(path)
        let size = Int64(file.data.count)
        guard let listed = listedFiles[path] ?? remoteView.entries[path], listed.size != size else { return file }
        if !RemoteVersion.same(file.info.version, listed.version) {
            let current = try await adapter.stat(path)
            if let current, current.size == size, RemoteVersion.same(current.version, file.info.version) { return file }
        }
        throw SyncAdapterError.rejected("read: \(size) bytes came for a file of \(listed.size) bytes")
    }

    /// A name the server stores in another Unicode form (``ListingIssue/Kind/nameNotNFC``) is left out of the
    /// listings, so a synchronized file, or all synchronized below a folder, of the same name is neither present nor
    /// deleted there: the run leaves it alone. A file that is listed under the plain name as well is synchronized as
    /// usual.
    func hideUnaddressablePaths() {
        // A plain name that was seen beside the other one is synchronized, also when an incremental listing does not
        // show it again.
        let alone = (state.listingIssues ?? []).filter {
            $0.kind == .nameNotNFC && $0.collidesWith == nil && $0.hasFolderTwin != true
        }
        let names = alone.map { issue in
            VaultPath.normalized(issue.name.hasSuffix("/") ? String(issue.name.dropLast()) : issue.name)
        }
        let hidden = Set(names).filter { remoteView.entries[$0] == nil && !remoteView.folders.contains($0) }
        guard !hidden.isEmpty else { return }
        func isHidden(_ path: String) -> Bool {
            var current = path
            while !current.isEmpty {
                if hidden.contains(current) { return true }
                current = VaultPathHelper.parent(of: current)
            }
            return false
        }
        func isListed(_ path: String) -> Bool {
            remoteView.entries[path] != nil || remoteView.folders.contains(path)
        }
        // Only what was synchronized can be taken for deleted. A file that is new here is uploaded as before.
        var known = Set(state.entries.keys)
        known.formUnion(state.folders ?? [])
        // What the listing names itself is addressable, whatever stands above it (an S3 marker is only a marker).
        for path in known where isHidden(path) && !isListed(path) {
            skippedPaths.insert(path)
            // The deletion has to be seen again: the change token stays.
            if remoteView.deleted.contains(path) { remoteScopeNarrowed = true }
        }
    }
}
