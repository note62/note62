import Foundation
import MCPKit
import NIOCore

/// Receives the body of an upload and stores it (docs/13): to a temporary file of the server, checked, then moved
/// into the vault. It knows nothing about the kind of key that allowed it.
struct UploadReceiver: Sendable {
    struct Refusal: Error, Equatable {
        var status: Int
        var message: String
    }

    var directory: URL
    var maxBytes: Int

    func receive<Body: AsyncSequence>(
        _ body: Body, contentLength: Int?, grant: UploadGrant, stillAllowed: @Sendable () -> Bool
    ) async throws -> (file: StoredAttachment, bytes: Int) where Body.Element == ByteBuffer {
        // Refused before anything is read, when the size is known.
        if let contentLength, contentLength > grant.size ?? maxBytes { throw Self.tooLarge }
        do {
            let staged = try StagedUpload(
                directory: directory, limit: maxBytes, expectedSize: grant.size ?? contentLength,
                sha256: grant.sha256)
            defer { staged.discard() }
            do {
                for try await piece in body { try staged.append(Data(piece.readableBytesView)) }
            } catch let failure as StagedUpload.Failure {
                throw failure
            } catch {
                throw StagedUpload.Failure.incomplete
            }
            try staged.finish()
            // The token may have been revoked while the bytes came.
            guard stillAllowed() else { throw Refusal(status: 404, message: "not found") }
            let stored = try await grant.slot.store(
                movingFrom: staged.url, temporaryPrefix: DAVStore.temporaryPrefix)
            return (stored, staged.size)
        } catch StagedUpload.Failure.tooLarge {
            throw Self.tooLarge
        } catch StagedUpload.Failure.incomplete {
            throw Refusal(status: 400, message: "The upload is incomplete; nothing was stored.")
        } catch StagedUpload.Failure.wrongChecksum {
            throw Refusal(status: 422, message: "The SHA-256 does not match; nothing was stored.")
        } catch StagedUpload.Failure.io {
            throw Refusal(status: 507, message: "The server cannot store the file now.")
        } catch let error as ToolError {
            throw Refusal(status: 409, message: error.message)
        }
    }

    private static let tooLarge = Refusal(status: 413, message: "The file is larger than allowed; nothing was stored.")
}
