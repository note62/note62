import Foundation
import VaultKit

// `fs/read_text_file` and `fs/write_text_file`: the agent reads and writes text files (docs/08, "Plná práva"). A file
// of the vault goes through the rules of the vault (hidden, excluded, locked) and writes through `Vault.writeNote`, the
// path the editor saves by, so open notes and the index follow. A file outside the vault goes straight to the disk
// (`ACPClient+OutsideFiles.swift`); a locked note is never touched there either.

extension ACPClient {
    /// Where an absolute path of the agent leads.
    enum FileTarget {
        /// A path inside the vault, relative to its root.
        case vault(String)
        /// A file somewhere else on the disk (symbolic links resolved).
        case outside(URL)
    }

    /// The vault-relative path of an absolute path of the agent, `nil` when it is not below the vault root.
    /// The root is compared with the case and the Unicode form folded: a case-insensitive volume opens the vault by
    /// `/USERS/me/VAULT` too, and such a path must not lead around the rules of the vault as "outside".
    func vaultRelativePath(_ parts: [String]) -> String? {
        let folded = parts.map { VaultPath.folded($0) }
        for root in rootPaths where parts.count > root.count {
            guard folded.prefix(root.count).elementsEqual(root.map { VaultPath.folded($0) }) else { continue }
            return parts.dropFirst(root.count).joined(separator: "/")
        }
        return nil
    }

    /// What an absolute path of the agent names. Relative paths, `.` and `..` are refused. A path below the vault root
    /// follows the rules of the vault. Any other path is resolved first: a link that leads into the vault is the vault
    /// file (so a link cannot lead around an excluded folder), anything else is outside.
    func fileTarget(_ path: String?) throws -> FileTarget {
        guard let path, path.hasPrefix("/") else { throw invalid("The path must be absolute.") }
        let parts = VaultPath.components(path)
        if parts.contains(".") || parts.contains("..") { throw invalid("The path must not contain '.' or '..'.") }
        if let relative = vaultRelativePath(parts) { return .vault(relative) }
        guard !parts.isEmpty else { throw invalid("The path must name a file.") }
        guard let resolved = Self.resolvingLinks(parts) else { throw invalid(Self.unavailable) }
        if let relative = vaultRelativePath(VaultPath.components(resolved.path)) { return .vault(relative) }
        return .outside(resolved)
    }

    /// The path with every symbolic link resolved, also in a file that does not exist yet (its folders are resolved
    /// and the missing rest is appended). `nil` for a link that leads nowhere.
    static func resolvingLinks(_ parts: [String]) -> URL? {
        var existing = parts
        var rest: [String] = []
        while !existing.isEmpty {
            var info = stat()
            if lstat("/" + existing.joined(separator: "/"), &info) == 0 { break }
            rest.insert(existing.removeLast(), at: 0)
        }
        guard let real = realpath("/" + existing.joined(separator: "/"), nil) else { return nil }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real)).appendingPathComponent(rest.joined(separator: "/"))
    }

    static let unavailable = "This path is not available to the agent."

    func readTextFile(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        let target = try fileTarget(params?["path"]?.stringValue)
        let startLine = params?["line"].flatMap { $0 == .null ? nil : $0.intValue }
        let limit = params?["limit"].flatMap { $0 == .null ? nil : $0.intValue }
        if let startLine, startLine < 1 { throw invalid("'line' starts at 1.") }
        if let limit, limit < 0 { throw invalid("'limit' must not be negative.") }

        let text: String
        switch target {
        case .vault(let relative):
            text = try readVaultFile(relative)
            eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        case .outside(let url):
            text = try readOutsideFile(url)
        }
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }

        return ["content": .string(ACPTextSlice.lines(of: text, from: startLine, limit: limit))]
    }

    func notFound(_ path: String) -> ACPError {
        .rpc(code: ACPErrorCode.resourceNotFound, message: "File not found: \(path)")
    }

    func lockedError() -> ACPError {
        .rpc(code: ACPErrorCode.resourceNotFound, message: AgentNoteAccess.lockedMessage)
    }

    private func readVaultFile(_ relative: String) throws -> String {
        guard !relative.isEmpty, !access.isHidden(relative) else { throw notFound(relative) }
        guard !AgentNoteAccess.isLocked(relative) else { throw lockedError() }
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
        if text.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") { throw lockedError() }
        return text
    }

    /// Writes the file at once, creating the folders and the file when they are missing. Nothing is asked.
    func writeTextFile(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        // Stop ends what the agent may change: a write sent after it (queued or late) is refused.
        guard sessions[sessionID]?.cancelling != true else { throw invalid("The turn was cancelled.") }
        let target = try fileTarget(params?["path"]?.stringValue)
        guard let content = params?["content"]?.stringValue else { throw invalid("Missing content.") }
        guard case .vault(let relative) = target else {
            if case .outside(let url) = target { try writeOutsideFile(content, to: url) }
            return [:]
        }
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
