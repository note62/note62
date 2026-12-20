import Foundation

/// Folders on S3 (#982): a folder is the zero-byte marker object `folder/` (see ``S3Adapter``).
extension S3Adapter {
    /// Makes the marker of the folder and of every folder above it. A marker that exists stays as it is.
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
        } else {
            // Without the condition, look first: an object of this name is never overwritten.
            let existing = try await session.send("HEAD", key: key)
            if existing.status == 200 { return }
            if existing.status != 404 { throw S3Session.failure(existing, "HeadObject", path: folder) }
        }
        let response = try await session.send("PUT", key: key, headers: headers, body: Data())
        switch response.status {
        case 200..<300, 412: return
        default: throw S3Session.failure(response, "PutObject", path: folder)
        }
    }

    /// Deletes the marker only when no other key lies below it (a file or the marker of a folder in it); otherwise
    /// throws ``SyncAdapterError/preconditionFailed(_:)``. S3 cannot make the check and the deletion one step: a
    /// file written in between stays, and the folder it lies in is made again by the device that has it.
    public func deleteFolder(_ path: String) async throws {
        let marker = session.key(path) + "/"
        let query = [
            (name: "list-type", value: "2"), (name: "encoding-type", value: "url"), (name: "prefix", value: marker),
            (name: "max-keys", value: "2"),
        ]
        let response = try await session.send("GET", query: query)
        guard response.status == 200 else { throw S3Session.failure(response, "ListObjectsV2", path: path) }
        let page = try S3ListPage.parse(response.body)
        if page.objects.contains(where: { $0.key != marker }) { throw SyncAdapterError.preconditionFailed(path) }
        let deletion = try await session.send("DELETE", key: marker)
        switch deletion.status {
        case 200, 202, 204, 404: return
        default: throw S3Session.failure(deletion, "DeleteObject", path: path)
        }
    }
}
