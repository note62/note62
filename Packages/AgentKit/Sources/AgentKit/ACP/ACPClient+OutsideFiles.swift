import Foundation
import VaultKit

// Files outside the vault (docs/08, "Plná práva"): the agent may read and write them like any program of the user.
// Only what the vault rules protect is kept: a locked note (`*.n62lock`, a locked payload under a plain name, a file
// with a `.n62lock` twin) is neither read nor overwritten, wherever it lies.

extension ACPClient {
    private static let lockedPayload = Data("N62LOCK ".utf8)
    private static let byteOrderMark = Data([0xEF, 0xBB, 0xBF])

    private static func hasLockedPayload(_ data: Data) -> Bool {
        var head = data.prefix(8 + byteOrderMark.count)
        if head.starts(with: byteOrderMark) { head = head.dropFirst(byteOrderMark.count) }
        return head.starts(with: lockedPayload)
    }

    private static func kind(of url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & mode_t(S_IFMT) : nil
    }

    func readOutsideFile(_ url: URL) throws -> String {
        guard !AgentNoteAccess.isLocked(url.path) else { throw lockedError() }
        guard Self.kind(of: url) == mode_t(S_IFREG), let handle = try? FileHandle(forReadingFrom: url) else {
            throw notFound(url.path)
        }
        defer { try? handle.close() }
        let limit = configuration.maxReadBytes
        guard let data = try? handle.read(upToCount: limit + 1) else { throw notFound(url.path) }
        guard data.count <= limit else {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file is too large to read.")
        }
        if Self.hasLockedPayload(data) { throw lockedError() }
        guard let text = NoteText.decode(data) else {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file is not valid UTF-8 text.")
        }
        return text
    }

    /// Writes the file atomically (temporary file, then rename), creating the missing folders.
    func writeOutsideFile(_ content: String, to url: URL) throws {
        guard !AgentNoteAccess.isLocked(url.path),
            Self.kind(of: URL(fileURLWithPath: url.path + Vault.lockedSuffix)) == nil
        else { throw invalid(Self.unavailable) }
        if let kind = Self.kind(of: url) {
            guard kind == mode_t(S_IFREG) else { throw invalid(Self.unavailable) }
            if let handle = try? FileHandle(forReadingFrom: url) {
                let head = (try? handle.read(upToCount: 8 + Self.byteOrderMark.count)) ?? Data()
                try? handle.close()
                if Self.hasLockedPayload(head) { throw invalid(Self.unavailable) }
            }
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.internalError, message: "The file cannot be written.")
        }
    }
}
