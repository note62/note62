import Foundation

// Folders (#982) and the removal of unaddressable names, apart from the actor body to keep it readable.
extension WebDAVAdapter {
    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        guard issue.kind == .nameNotNFC else { throw SyncAdapterError.rejected("not a name in another Unicode form") }
        // Only a file: a collection of that name (a folder in NFD) would go with everything in it, which no local
        // file replaces. A redirect is a folder asked for without "/" (Apache); a name that is gone needs nothing.
        var resources = try await session.propfind(issue.name, depth: "0", collection: false, normalizing: false)
        if resources == nil {
            resources = try await session.propfind(issue.name, depth: "0", collection: true, normalizing: false)
        }
        guard let resources else { return }
        guard !resources.contains(where: \.isCollection) else {
            throw SyncAdapterError.rejected("not a file: \(issue.name)")
        }
        let response = try await session.send("DELETE", issue.name, normalizing: false)
        switch response.status {
        case 200, 202, 204, 404: return
        default: throw WebDAVSession.failure(response, "DELETE", path: issue.name)
        }
    }

    /// A server that folds case answers `MKCOL Old` with 405 when `old` exists: the folder is checked in its spelling.
    public func createFolder(_ path: String) async throws {
        try await session.ensureFolder(path)
        guard let own = try await session.propfind(path, depth: "0", collection: true)?.first,
            let names = session.relativePath(ofHref: own.href)
        else { return }
        guard names.normalized.unicodeScalars.elementsEqual(path.unicodeScalars) else {
            throw SyncAdapterError.preconditionFailed(path)
        }
    }

    /// Looks into the folder first and deletes it only when it is empty, under a condition that makes the `DELETE`
    /// fail (412) when a file was put there in between, instead of taking the file with the folder: `note62d` is asked
    /// to delete only an empty folder, other servers get the folder's ETag in `If-Match` where the probe proved that it
    /// follows every change below (``WebDAVServerProfile/deletesFoldersSafely``). Any other server keeps the folder:
    /// a `DELETE` of a collection takes everything in it, so it is never sent without a condition (#1017).
    @discardableResult
    public func deleteFolder(_ path: String) async throws -> Bool {
        guard profile.deletesFoldersSafely else { return false }
        guard let resources = try await session.propfind(path, depth: "1", collection: true) else { return true }
        var own: DAVResource?
        for resource in resources {
            guard let names = session.relativePath(ofHref: resource.href) else { continue }
            guard names.normalized.unicodeScalars.elementsEqual(path.unicodeScalars) else {
                throw SyncAdapterError.preconditionFailed(path)  // something is in it
            }
            own = resource
        }
        guard let own else { return true }
        guard own.isCollection else { throw SyncAdapterError.rejected("not a folder: \(path)") }
        var headers: [String: String] = [:]
        if profile.deletesOnlyEmptyFolders {
            headers["X-Note62-Delete-If-Empty"] = "1"
        } else if let etag = own.etag {
            headers["If-Match"] = etag
        } else {
            return false
        }
        let response = try await session.send("DELETE", path, collection: true, headers: headers)
        switch response.status {
        case 200, 202, 204, 404: return true
        case 412: throw SyncAdapterError.preconditionFailed(path)
        default: throw WebDAVSession.failure(response, "DELETE", path: path)
        }
    }
}
