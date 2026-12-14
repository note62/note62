import Foundation

// `fs/read_text_file` and `fs/write_text_file` with full access (docs/08, "Plný přístup"): the agent works as it would
// in a terminal. The client reads and writes the files itself, anywhere the account of the person can, with no
// proposal and no restriction to the vault. What it changed inside the vault is found by the comparison at the end of
// the turn and shown with a diff and a way back (`ACPChangeTracker`), like the changes of the agent's own tools.
//
// Locked notes need no rule of their own: on the disk they are encrypted files, and that is all the agent can read or
// overwrite; nothing is decrypted here. Folders excluded from agents are not hidden from the agent either: the
// exclusion only decides what Note62 itself hands over as context.

extension ACPClient {
    /// The file at an absolute path of the agent. `..` and `.` are resolved; a symbolic link is followed.
    private func fullAccessURL(_ path: String?) throws -> URL {
        guard let path, path.hasPrefix("/") else { throw invalid("The path must be absolute.") }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    func readTextFileFully(_ params: JSONValue?) async throws -> JSONValue {
        let sessionID = try knownSession(params)
        let url = try fullAccessURL(params?["path"]?.stringValue)
        let startLine = params?["line"].flatMap { $0 == .null ? nil : $0.intValue }
        let limit = params?["limit"].flatMap { $0 == .null ? nil : $0.intValue }
        if let startLine, startLine < 1 { throw invalid("'line' starts at 1.") }
        if let limit, limit < 0 { throw invalid("'limit' must not be negative.") }

        // The file is read away from the client, so a slow disk does not hold up the other messages.
        let target = url.resolvingSymlinksInPath()
        let maxBytes = configuration.maxReadBytes
        let text = try await Task.detached { try Self.readUTF8(target, maxBytes: maxBytes) }.value
        // A note of the vault is evidence of the conversation (what the agent read may be protected later). It is the
        // file that was read, so a link outside the vault to a note counts, and a link inside to elsewhere does not.
        if let relative = try? relativePath(target.path) {
            eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        }
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }
        return ["content": .string(ACPTextSlice.lines(of: text, from: startLine, limit: limit))]
    }

    /// Reads a regular file, never more than `maxBytes`. `target` has its links resolved already, so the size is the
    /// file's own; a pipe or a device is refused before it is opened, as opening it could wait forever.
    nonisolated private static func readUTF8(_ target: URL, maxBytes: Int) throws -> String {
        let type: FileAttributeType
        do {
            type =
                try FileManager.default.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType
                ?? .typeUnknown
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file does not exist.")
        }
        guard type != .typeDirectory else { throw invalidParams("The path is a folder.") }
        guard type == .typeRegular else { throw invalidParams("The path is not a regular file.") }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: target)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file cannot be read.")
        }
        guard data.count <= maxBytes else { throw invalidParams("The file is too large.") }
        guard let text = String(data: data, encoding: .utf8) else { throw invalidParams("The file is not UTF-8 text.") }
        return text
    }

    nonisolated private static func invalidParams(_ message: String) -> ACPError {
        .rpc(code: ACPErrorCode.invalidParams, message: message)
    }

    func writeTextFileFully(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        let url = try fullAccessURL(params?["path"]?.stringValue)
        guard let content = params?["content"]?.stringValue else { throw invalid("Missing content.") }
        guard sessions[sessionID]?.cancelling != true else {
            throw ACPError.rpc(code: ACPErrorCode.requestCancelled, message: "The turn was cancelled.")
        }
        // A link stays a link: the file it leads to is written, as a terminal would.
        let target = url.resolvingSymlinksInPath()
        do {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: target, options: .atomic)
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.internalError, message: "The file cannot be written.")
        }
        return [:]
    }
}
