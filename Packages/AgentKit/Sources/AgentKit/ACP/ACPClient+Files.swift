import Foundation
import VaultKit

// `fs/read_text_file` and `fs/write_text_file`: the agent reads and writes the text files of the vault (docs/08, "Plná
// práva"). Writes go through `Vault.writeNote`, the path the editor saves by, so open notes and the index follow.

extension ACPClient {
    /// The vault-relative path of an absolute path of the agent. Fails closed: relative paths, `.` and `..`, and
    /// everything outside the vault root are refused.
    func relativePath(_ path: String?) throws -> String {
        guard let path, path.hasPrefix("/") else { throw invalid("The path must be absolute.") }
        let parts = VaultPath.components(path)
        if parts.contains(".") || parts.contains("..") { throw invalid("The path must not contain '.' or '..'.") }
        for root in rootPaths where parts.count > root.count && Array(parts.prefix(root.count)) == root {
            return parts.dropFirst(root.count).joined(separator: "/")
        }
        throw invalid("The path is outside the vault.")
    }

    static let unavailable = "This path is not available to the agent."

    func readTextFile(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        let relative = try relativePath(params?["path"]?.stringValue)
        let startLine = params?["line"].flatMap { $0 == .null ? nil : $0.intValue }
        let limit = params?["limit"].flatMap { $0 == .null ? nil : $0.intValue }
        if let startLine, startLine < 1 { throw invalid("'line' starts at 1.") }
        if let limit, limit < 0 { throw invalid("'limit' must not be negative.") }

        guard !relative.isEmpty, !access.isHidden(relative) else { throw notFound(relative) }
        guard !AgentNoteAccess.isLocked(relative) else {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: AgentNoteAccess.lockedMessage)
        }
        let text: String
        do {
            text = try access.vault.readNote(at: relative, maxBytes: configuration.maxReadBytes)
        } catch VaultError.fileTooLarge {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file is too large to read.")
        } catch VaultError.notUTF8 {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file is not valid UTF-8 text.")
        } catch {
            throw notFound(relative)
        }
        // A locked payload saved under a plain name.
        if text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: AgentNoteAccess.lockedMessage)
        }
        eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }

        return ["content": .string(ACPTextSlice.lines(of: text, from: startLine, limit: limit))]
    }

    private func notFound(_ path: String) -> ACPError {
        .rpc(code: ACPErrorCode.resourceNotFound, message: "File not found: \(path)")
    }

    /// Writes the file at once, creating the folders and the file when they are missing. Nothing is asked.
    func writeTextFile(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        // Stop ends what the agent may change: a write sent after it (queued or late) is refused.
        guard sessions[sessionID]?.cancelling != true else { throw invalid("The turn was cancelled.") }
        let relative = try relativePath(params?["path"]?.stringValue)
        guard let content = params?["content"]?.stringValue else { throw invalid("Missing content.") }
        guard !access.isHidden(relative), !AgentNoteAccess.isLocked(relative) else { throw invalid(Self.unavailable) }
        // A locked payload saved under a plain name (or a note with a `.n62lock` twin) is never overwritten.
        if access.isPresent(relative), !access.isPlainNote(relative) { throw invalid(Self.unavailable) }
        do {
            try access.vault.writeNote(content, to: relative)
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.internalError, message: "The file cannot be written.")
        }
        return [:]
    }
}
