import Foundation
import MCPKit

/// The MCP tool `request_upload` (docs/08): a one-time address an agent sends a file to with HTTP, so that the file
/// never has to go through the model as base64.
struct UploadTool {
    static let name = "request_upload"

    var vault: String
    var token: AccessToken
    /// The address of the vault as the client sees it (`https://host/v/name`).
    var base: String
    var links: UploadLinks
    var writes: NoteWriteConfiguration
    var audit: AuditLog
    var limiter: RateLimiter

    func tool() -> MCPTool {
        let limit = links.limits.maxBytes
        return MCPTool(
            name: Self.name, title: "Upload a file",
            description:
                "Gives a one-time address to send one file to with HTTP PUT (no base64, at most \(limit) bytes). "
                + "The file goes to the 'attachments' folder next to 'note', in 'folder', or in the root of the "
                + "vault, under a unique name; it never replaces a file. The address works once and for "
                + "\(Int(UploadConfiguration.lifetime / 60)) minutes; a failed upload may be repeated. The answer "
                + "has an example command. The reply to the upload has the final path and a link for a note.",
            inputSchema: [
                "type": "object", "additionalProperties": false, "required": ["name"],
                "properties": [
                    "name": ["type": "string", "description": "File name with its extension, e.g. 'scan.pdf'."],
                    "note": ["type": "string", "description": "Path of the note the file belongs to."],
                    "folder": ["type": "string", "description": "Or an existing folder it belongs to."],
                    "size": ["type": "integer", "description": "Size in bytes, if known."],
                    "sha256": ["type": "string", "description": "SHA-256 of the file (hex), to be verified."],
                ],
            ],
            readOnly: false,
            handler: { arguments in try await self.call(arguments) })
    }

    private func call(_ arguments: ToolArguments) async throws -> ToolOutput {
        do {
            return try await makeLink(arguments)
        } catch let error as ToolError {
            await record(.refused, error.message)
            throw error
        }
    }

    private func makeLink(_ arguments: ToolArguments) async throws -> ToolOutput {
        let unknown = Set(arguments.values.keys).subtracting(["name", "note", "folder", "size", "sha256"])
        guard unknown.isEmpty else { throw ToolError("Unknown argument: \(unknown.sorted().joined(separator: ", "))") }
        do {
            try await audit.prepare()
        } catch {
            throw ToolError("Uploading is not available now: the audit log cannot be written.")
        }
        let name = try arguments.requiredString("name")
        let size = try arguments.int("size")
        if let size, size < 1 || size > links.limits.maxBytes {
            throw ToolError("The file must have 1 to \(links.limits.maxBytes) bytes.")
        }
        let sha256 = try arguments.string("sha256")?.lowercased()
        if let sha256, !SecretDigest.isDigest(SecretDigest.prefix + sha256) {
            throw ToolError("'sha256' must be 64 hexadecimal digits.")
        }
        guard limiter.take("upload-link:\(token.name)", perMinute: links.limits.perMinute) == nil else {
            throw ToolError("Too many upload links in a minute. Wait a moment and try again.")
        }
        let slot = try AttachmentSlot(
            name: name, note: arguments.string("note"), folder: arguments.string("folder"), writes: writes,
            actor: WriteActor(name: token.name, proposalsOnly: token.writeMode == .proposals))
        let expires = await links.expiry()
        let grant = UploadGrant(
            vault: vault, token: token.name, secret: token.secret, slot: slot, size: size, sha256: sha256,
            expires: expires)
        guard let key = await links.add(grant) else {
            throw ToolError("Too many upload links are open. Use one of them or wait until they expire.")
        }
        await record(.applied, "made an upload link")
        let url = "\(base)/upload/\(key)"
        return ToolOutput([
            "url": .string(url), "method": "PUT", "expires": .string(expires.ISO8601Format()),
            "max_bytes": .int(size ?? links.limits.maxBytes),
            "curl": .string("curl --fail-with-body -T <file> '\(url)'"),
        ])
    }

    private func record(_ outcome: WriteOutcome, _ summary: String) async {
        try? await audit.append(
            WriteAuditEntry(
                time: Date(), token: token.name, tool: Self.name, path: nil, outcome: outcome,
                summary: WriteAuditEntry.clean(summary)))
    }
}
