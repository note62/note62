import Foundation
import IndexKit
import MCPKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// note62-mcp: the read-only MCP server of Note62 over stdio, for trying it out with an agent or by hand.
// Messages are lines of JSON on stdin and stdout; diagnostics go to stderr.

let usage = """
    Usage: note62-mcp --vault <folder> [options]

      --vault <folder>      the vault to serve (required)
      --exclude <folder>    a vault-relative folder hidden from agents (repeatable)
      --index-dir <folder>  where the search index lives (default: the application support folder of Note62)
      --no-sync             do not bring the index up to date before serving
      --allow-init          open a folder that is not a Note62 vault yet (creates .note62/vault.json in it)
      --help                this text

    The server only reads: it never changes a note. Locked notes and excluded folders are not available to agents.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

var vaultPath: String?
var excluded: [String] = []
var indexDirectory: URL?
var sync = true
var allowInit = false
var arguments = CommandLine.arguments.dropFirst()

@MainActor func value(of flag: String) -> String {
    guard let next = arguments.popFirst() else { fail("\(flag) needs a value") }
    return next
}

while let argument = arguments.popFirst() {
    switch argument {
    case "--vault": vaultPath = value(of: "--vault")
    case "--exclude":
        do {
            excluded.append(try NoteAccess.validatedExclusion(value(of: "--exclude")))
        } catch let error as ToolError {
            fail(error.message)
        } catch {
            fail("\(error)")
        }
    case "--index-dir":
        indexDirectory = URL(fileURLWithPath: value(of: "--index-dir"), isDirectory: true)
    case "--no-sync": sync = false
    case "--allow-init": allowInit = true
    case "--help", "-h":
        print(usage)
        exit(0)
    default: fail("Unknown argument: \(argument)\n\n\(usage)")
    }
}
guard let vaultPath else { fail(usage) }

// Writing to a closed pipe must be an error, not a signal that kills the server.
signal(SIGPIPE, SIG_IGN)

@Sendable func log(_ message: String) {
    FileHandle.standardError.write(Data(("note62-mcp: " + message + "\n").utf8))
}

let root = URL(fileURLWithPath: vaultPath, isDirectory: true)
let manifest = root.appendingPathComponent(".note62/vault.json")
if !allowInit && !FileManager.default.fileExists(atPath: manifest.path) {
    fail("\(vaultPath) is not a Note62 vault (no .note62/vault.json). Open it in Note62 first or use --allow-init.")
}

do {
    let vault = try Vault.open(at: root)
    let index = try VaultIndex.open(vault: vault, directory: indexDirectory)
    var refresher: Task<Void, Never>?
    if sync {
        let indexer = VaultIndexer(vault: vault, index: index)
        let report = try await indexer.sync()
        log("index ready: \(report.added) added, \(report.updated) updated, \(report.removed) removed")
        // Notes change while the server runs; bring the index up to date every few seconds.
        refresher = keepIndexFresh(indexer, onError: { log("index refresh failed: \($0)") })
    }
    defer { refresher?.cancel() }
    let configuration = NoteToolsConfiguration(vault: vault, index: index, excludedFolders: excluded)
    let server = MCPServer(
        info: MCPServerInfo(name: "note62-mcp", title: "Note62", version: "0.1.0"),
        instructions: """
            Read-only access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read \
            one (long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and \
            list_tasks for the tasks. Locked notes cannot be read.
            """,
        tools: readOnlyNoteTools(configuration), log: { log($0) })
    log("serving \(vault.name) on stdio")
    await StdioTransport(input: .standardInput, output: .standardOutput).run(server: server)
} catch {
    fail("Cannot start: \(error)")
}
