import Foundation
import VaultKit

// `fs/read_text_file`: what the agent may read, always through the vault (docs/08, "Soukromí").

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

        let text: String
        do {
            text = try access.readText(relative, maxBytes: configuration.maxReadBytes)
        } catch let error as ToolError {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: error.message)
        }
        eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }

        return ["content": .string(ACPTextSlice.lines(of: text, from: startLine, limit: limit))]
    }
}
