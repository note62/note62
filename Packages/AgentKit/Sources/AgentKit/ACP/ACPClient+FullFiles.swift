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

    func readTextFileFully(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        let url = try fullAccessURL(params?["path"]?.stringValue)
        let startLine = params?["line"].flatMap { $0 == .null ? nil : $0.intValue }
        let limit = params?["limit"].flatMap { $0 == .null ? nil : $0.intValue }
        if let startLine, startLine < 1 { throw invalid("'line' starts at 1.") }
        if let limit, limit < 0 { throw invalid("'limit' must not be negative.") }

        let text = try readUTF8(url)
        // A note of the vault is evidence of the conversation (what the agent read may be protected later).
        if let relative = try? relativePath(url.path) {
            eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        }
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }
        return ["content": .string(ACPTextSlice.lines(of: text, from: startLine, limit: limit))]
    }

    /// Reads the file a link leads to, never more than `maxReadBytes`: the size of a link is its own, not its target's.
    private func readUTF8(_ url: URL) throws -> String {
        let target = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) else {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file does not exist.")
        }
        guard !isDirectory.boolValue else { throw invalid("The path is a folder.") }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: target)
            defer { try? handle.close() }
            data = try handle.read(upToCount: configuration.maxReadBytes + 1) ?? Data()
        } catch {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: "The file cannot be read.")
        }
        guard data.count <= configuration.maxReadBytes else { throw invalid("The file is too large.") }
        guard let text = String(data: data, encoding: .utf8) else { throw invalid("The file is not UTF-8 text.") }
        return text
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
