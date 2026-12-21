import Foundation

/// Folders on S3 (#982): a folder is the zero-byte marker object `folder/` (see ``S3Adapter``).
extension S3Adapter {
    /// Makes the marker of the folder and of every folder above it. A marker that exists stays as it is; an object of
    /// that name with content is no marker and is never overwritten: the folder is refused
    /// (``SyncAdapterError/rejected(_:)``), so the engine does not take it for synchronized.
    public func createFolder(_ path: String) async throws {
        var chain: [String] = []
        var folder = path
        while !folder.isEmpty {
            chain.append(folder)
            folder = folder.lastIndex(of: "/").map { String(folder[..<$0]) } ?? ""
        }
        for folder in chain.reversed() { try await putMarker(folder) }
    }

    private func putMarker(_ folder: String) async throws {
        let key = session.key(folder) + "/"
        var headers = ["Content-Type": "application/x-directory"]
        if profile.conditionalCreate {
            headers["If-None-Match"] = "*"
        } else if try await existingMarker(key, folder: folder) {
            // Without the condition, look first: an object of this name is never overwritten.
            return
        }
        let response = try await session.send("PUT", key: key, headers: headers, body: Data())
        switch response.status {
        case 200..<300: return
        case 412:
            // Something has the name already: a marker is fine, an object with content is not one.
            if try await existingMarker(key, folder: folder) { return }
            throw SyncAdapterError.preconditionFailed(folder)
        default: throw S3Session.failure(response, "PutObject", path: folder)
        }
    }

    /// Whether `key` is a marker (an empty object); `false` when there is nothing. Throws when the object has content.
    private func existingMarker(_ key: String, folder: String) async throws -> Bool {
        let response = try await session.send("HEAD", key: key)
        switch response.status {
        case 200:
            guard Int64(response.headers["content-length"] ?? "") == 0 else { throw Self.notAMarker(folder) }
            return true
        case 404: return false
        default: throw S3Session.failure(response, "HeadObject", path: folder)
        }
    }

    private static func notAMarker(_ folder: String) -> SyncAdapterError {
        .rejected("an object with content has the name of the folder marker: \(folder)/")
    }

    /// Deletes the marker only when no other key lies below it (a file or the marker of a folder in it); otherwise
    /// throws ``SyncAdapterError/preconditionFailed(_:)``. An object of the marker's name with content is no marker and
    /// is never deleted (``SyncAdapterError/rejected(_:)``). The deletion is conditioned on the version of the marker
    /// where the service can do that. Otherwise S3 cannot make the check and the deletion one step: a file written in
    /// between stays, and the folder it lies in is made again by the device that has it. That window loses no file:
    /// deleting a key never takes the keys below it (unlike a WebDAV `DELETE` of a collection), so the folder is
    /// always deleted here (#1017).
    @discardableResult
    public func deleteFolder(_ path: String) async throws -> Bool {
        let marker = session.key(path) + "/"
        let query = [
            (name: "list-type", value: "2"), (name: "encoding-type", value: "url"), (name: "prefix", value: marker),
            (name: "max-keys", value: "2"),
        ]
        let response = try await session.send("GET", query: query)
        guard response.status == 200 else { throw S3Session.failure(response, "ListObjectsV2", path: path) }
        let page = try S3ListPage.parse(response.body)
        if page.objects.contains(where: { $0.key != marker }) { throw SyncAdapterError.preconditionFailed(path) }
        guard let object = page.objects.first else { return true }
        guard object.size == 0 else { throw Self.notAMarker(path) }
        var headers: [String: String] = [:]
        if profile.conditionalDelete, !object.etag.isEmpty { headers["If-Match"] = Self.strong(object.etag) }
        let deletion = try await session.send("DELETE", key: marker, headers: headers)
        switch deletion.status {
        case 200, 202, 204, 404: return true
        default: throw S3Session.failure(deletion, "DeleteObject", path: path)
        }
    }
}
