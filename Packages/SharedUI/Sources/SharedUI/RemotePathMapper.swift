import AgentKit
import Foundation
import VaultKit

/// Turns the paths a remote agent reports into paths of the local vault. The server runs the agent in a working copy
/// of the vault under a directory the client is never told, so a tool call names `<server directory>/Journal/a.md`
/// where the panel needs `Journal/a.md`. The directory is learned from the first path whose rest names a note that
/// exists in the vault, and replaced with the root of the vault after that.
struct RemotePathMapper {
    private(set) var serverRoot: String?

    mutating func reset() { serverRoot = nil }

    /// `call` with the server's directory replaced by `vaultRoot`; `exists` tells whether a vault-relative path is a file
    /// of the vault.
    mutating func map(_ call: ACPToolCall, vaultRoot: URL, exists: (String) -> Bool) -> ACPToolCall {
        if serverRoot == nil { learn(from: call, vaultRoot: vaultRoot, exists: exists) }
        guard let serverRoot else { return call }
        let from = serverRoot + "/"
        let to = vaultRoot.standardizedFileURL.path + "/"
        func fix(_ text: String) -> String { text.replacingOccurrences(of: from, with: to) }
        var result = call
        result.title = call.title.map(fix)
        result.locations = call.locations?.map { location in
            var location = location
            location.path = fix(location.path)
            return location
        }
        result.content = call.content?.map { content in
            switch content {
            case .text(let text): .text(fix(text))
            case .diff(let path, let old, let new): .diff(path: fix(path), oldText: old, newText: new)
            case .terminal, .other: content
            }
        }
        result.rawInput = call.rawInput.map { Self.mapped($0, fix) }
        return result
    }

    private mutating func learn(from call: ACPToolCall, vaultRoot: URL, exists: (String) -> Bool) {
        var candidates = call.locations?.map(\.path) ?? []
        if let input = call.rawInput { candidates += Self.paths(in: input) }
        for path in candidates where path.hasPrefix("/") {
            let parts = VaultPath.components(path)
            for skipped in 1..<max(parts.count, 1) {
                let relative = parts[skipped...].joined(separator: "/")
                if exists(relative) {
                    serverRoot = "/" + parts[..<skipped].joined(separator: "/")
                    return
                }
            }
        }
    }

    private static let pathKeys: Set<String> = ["path", "file_path", "filePath", "notebook_path", "file"]

    private static func paths(in value: JSONValue) -> [String] {
        guard case .object(let fields) = value else { return [] }
        return fields.compactMap { key, field in
            if pathKeys.contains(key), case .string(let text) = field { return text }
            return nil
        }
    }

    private static func mapped(_ value: JSONValue, _ fix: (String) -> String) -> JSONValue {
        switch value {
        case .string(let text): .string(fix(text))
        case .array(let items): .array(items.map { mapped($0, fix) })
        case .object(let fields): .object(fields.mapValues { mapped($0, fix) })
        case .null, .bool, .int, .double: value
        }
    }
}
