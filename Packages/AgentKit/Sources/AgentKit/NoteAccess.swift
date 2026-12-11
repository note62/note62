import Foundation
import VaultKit

/// What the agent may see (docs/08 "Soukromí", docs/16). One place decides it, and every tool, every attached
/// note and every proposal asks before a path or a text reaches the model or the disk.
///
/// Invisible to the agent, and not distinguishable from "does not exist": the ignored paths of the vault
/// (`IgnoreRules`), `.note62/`, the trash and the folders the user excluded from agents. Locked notes
/// (`*.md.n62lock`) are invisible as well: their name is not listed and their content is never read. Locked notes
/// are not in the index either, so search and tasks never contain them.
public struct AgentNoteAccess: Sendable {
    public let vault: Vault
    /// Vault-relative folders excluded from agents.
    public let excludedFolders: [String]

    public init(vault: Vault, excludedFolders: [String] = []) {
        self.vault = vault
        self.excludedFolders = excludedFolders.map { VaultPath.components($0).joined(separator: "/") }
            .filter { !$0.isEmpty }
    }

    public static func isLocked(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".n62lock")
    }

    static func isMarkdown(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md")
    }

    /// Ignored, internal or excluded from agents.
    public func isHidden(_ path: String, isDirectory: Bool = false) -> Bool {
        if vault.isExcluded(path, isDirectory: isDirectory) { return true }
        return excludedFolders.contains { VaultPath.isDescendant(path, of: $0) }
    }

    /// A Markdown note the agent may read and propose changes to.
    public func canUse(_ path: String) -> Bool {
        !path.isEmpty && !Self.isLocked(path) && Self.isMarkdown(path) && !isHidden(path)
    }

    /// Normalizes an argument that is a path: no `.` or `..`, no leading or trailing slash.
    func normalizedPath(_ argument: String) throws -> String {
        let parts = VaultPath.components(argument)
        if parts.contains(".") || parts.contains("..") {
            throw ToolError("Invalid path: '.' and '..' are not allowed.")
        }
        return parts.joined(separator: "/")
    }

    /// Reads a note the agent may see. Everything the agent must not see (hidden, locked, unreadable) is reported as
    /// "not found", except the text that says why a locked note is missing.
    func readText(_ path: String, maxBytes: Int) throws -> String {
        let notFound = ToolError("Note not found: \(path)")
        guard !path.isEmpty, !isHidden(path) else { throw notFound }
        if Self.isLocked(path) { throw ToolError(Self.lockedMessage) }
        guard Self.isMarkdown(path) else { throw ToolError("Only Markdown notes (.md) can be read.") }
        do {
            let text = try vault.readNote(at: path)
            if text.utf8.count > maxBytes {
                throw ToolError("The note is larger than \(maxBytes) bytes and is not read.")
            }
            // A locked payload saved under a `.md` name.
            if text.hasPrefix("N62LOCK ") { throw ToolError(Self.lockedMessage) }
            return text
        } catch let error as ToolError {
            throw error
        } catch VaultError.notUTF8 {
            throw ToolError("The note is not valid UTF-8 text.")
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            throw notFound
        } catch {
            throw ToolError("The note cannot be read.")
        }
    }

    static let lockedMessage = "This note is locked. Its content is not available to the agent."
}

/// An error a tool reports to the model (`is_error` tool result). The text is for the model, keep it short.
public struct ToolError: Error, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}
