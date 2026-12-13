import Foundation
import Note62dKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// note62d: the headless server of Note62 (docs/13). Reads `note62d.toml` and the environment, serves the MCP
// endpoint, the iCal feeds and the WebDAV sync server of the vaults over HTTP until it gets SIGINT or SIGTERM.

let usage = """
    Usage: note62d [--config <file>]
           note62d --check-sqlite
           note62d history <path> [--vault <name>] [--config <file>]
           note62d restore <path> [--version <id>] [--vault <name>] [--config <file>]
           note62d tokens list [--config <file>]
           note62d tokens add <name> [--permission read|write|propose] [--vault <name>]... [--scope mcp|dav|acp]...
           note62d tokens revoke <name>

      --config <file>   the configuration file (default: $NOTE62D_CONFIG, else ./note62d.toml when it exists)
      --version         print the version
      --check-sqlite    print the SQLite in use and check it (FTS5, tokenizer, version); exit code 2 when it fails
      --help            this text

    tokens manages the token store ([server] token_store): list shows the tokens without their secrets, add makes one
    and prints its secret once (only a digest is kept), revoke stops one at once, even in a running server.

    history lists the saved versions of a note (what the writes of agents replaced), newest first; restore puts
    one back (the newest when --version is not given) and keeps the text it replaces as a version too.

    Settings come from the file and from NOTE62D_* environment variables (the environment wins):
    NOTE62D_VAULT, NOTE62D_INDEX_DIR, NOTE62D_STATE_DIR, NOTE62D_AUDIT_MAX_BYTES, NOTE62D_EXCLUDE,
    NOTE62D_ALLOW_INIT, NOTE62D_HOST, NOTE62D_PORT,
    NOTE62D_TIMEZONE, NOTE62D_ALLOWED_ORIGINS, NOTE62D_TOKENS (name:read|write|propose:secret, comma separated),
    NOTE62D_ICAL_FEEDS (name:secret, comma separated), NOTE62D_DAV, NOTE62D_DAV_MAX_REQUEST_BYTES,
    NOTE62D_TRUST_FORWARDED, NOTE62D_PUBLIC_PATH, NOTE62D_TOKEN_STORE, NOTE62D_METRICS, NOTE62D_METRICS_TOKEN,
    NOTE62D_HEALTHZ_PUBLIC, NOTE62D_REQUESTS_PER_MINUTE, NOTE62D_DAV_REQUESTS_PER_MINUTE, NOTE62D_FAILED_LOGINS,
    NOTE62D_TRUSTED_PROXIES. Several vaults need the file ([[vaults]]). See docs/13-headless.md.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let environment = ProcessInfo.processInfo.environment
var configPath = environment["NOTE62D_CONFIG"]
var arguments = CommandLine.arguments.dropFirst()
var command: String?
var commandPath: String?
var vaultName: String?
var versionID: String?
var tokenAction: String?
var tokenName: String?
var tokenPermission = "read"
var tokenVaults: [String] = []
var tokenScopes: [String] = []
var checkSQLite = false
while let argument = arguments.popFirst() {
    switch argument {
    case "history", "restore":
        guard command == nil else { fail("Unknown argument: \(argument)\n\n\(usage)") }
        command = argument
        guard let path = arguments.popFirst(), !path.hasPrefix("--") else {
            fail("\(argument) needs the path of a note")
        }
        commandPath = path
    case "tokens":
        guard command == nil else { fail("Unknown argument: \(argument)\n\n\(usage)") }
        command = argument
        guard let action = arguments.popFirst(), ["list", "add", "revoke"].contains(action) else {
            fail("tokens needs list, add or revoke")
        }
        tokenAction = action
        if action != "list" {
            guard let name = arguments.popFirst(), !name.hasPrefix("--") else { fail("tokens \(action) needs a name") }
            tokenName = name
        }
    case "--permission" where command == "tokens":
        guard let value = arguments.popFirst() else { fail("--permission needs a value") }
        tokenPermission = value
    case "--scope" where command == "tokens":
        guard let value = arguments.popFirst() else { fail("--scope needs a value") }
        tokenScopes.append(value)
    case "--vault":
        guard let value = arguments.popFirst() else { fail("--vault needs a value") }
        vaultName = value
        tokenVaults.append(value)
    case "--version" where command == "restore":
        guard let value = arguments.popFirst() else { fail("--version needs a version id") }
        versionID = value
    case "--config":
        guard let value = arguments.popFirst() else { fail("--config needs a value") }
        configPath = value
    case "--version":
        print("note62d \(NoteServer.version)")
        exit(0)
    case "--check-sqlite":
        checkSQLite = true
    case "--help", "-h":
        print(usage)
        exit(0)
    default:
        fail("Unknown argument: \(argument)\n\n\(usage)")
    }
}

if checkSQLite {
    do {
        let capabilities = try SQLiteCapabilities.check()
        print("\(capabilities)\nFTS5 and \(SQLiteCapabilities.tokenizer): ok")
        exit(0)
    } catch {
        fail("SQLite is not usable: \(error)")
    }
}

// Writing to a closed connection must be an error, not a signal that kills the server.
signal(SIGPIPE, SIG_IGN)

do {
    var text: String?
    if let configPath {
        guard let contents = try? String(contentsOfFile: configPath, encoding: .utf8) else {
            fail("Cannot read the configuration file \(configPath)")
        }
        text = contents
    } else if FileManager.default.fileExists(atPath: "note62d.toml") {
        text = try String(contentsOfFile: "note62d.toml", encoding: .utf8)
    }
    let configuration = try ServerConfiguration.parse(fileText: text, environment: environment)
    if command == "tokens", let tokenAction {
        let store = configuration.tokenStore.map { TokenStore(path: $0) }
        if tokenAction == "list" {
            for line in try TokenCommands.list(store: store, configuration: configuration) { print(line) }
            exit(0)
        }
        guard let store else { fail("Set [server] token_store (or NOTE62D_TOKEN_STORE) to a file for the tokens.") }
        guard let tokenName else { fail("tokens \(tokenAction) needs a name") }
        if tokenAction == "add" {
            let secret = try TokenCommands.add(
                NewToken(name: tokenName, permission: tokenPermission, vaults: tokenVaults, scopes: tokenScopes),
                store: store,
                configuration: configuration)
            print("Token '\(tokenName)' made. The secret is shown now and kept nowhere (only its digest is):")
            print(secret)
        } else {
            try TokenCommands.revoke(name: tokenName, store: store)
            print("Token '\(tokenName)' revoked.")
        }
        exit(0)
    }
    if let command, let commandPath {
        let history = try VaultHistory(configuration: configuration, vault: vaultName)
        let versions = try await history.versions(of: commandPath)
        if command == "history" {
            if versions.isEmpty { print("No saved versions of \(commandPath).") }
            for version in versions {
                print(
                    "\(version.id)  \(version.time.ISO8601Format())  \(version.size) bytes  \(version.reason.rawValue)")
            }
        } else {
            let restored = try await history.restore(commandPath, versionID: versionID)
            print("Restored \(commandPath) to the version of \(restored.time.ISO8601Format()) (\(restored.id)).")
        }
        exit(0)
    }
    // The search index needs FTS5 and a tokenizer; a SQLite without them must stop the start with a clear message.
    let sqlite = try SQLiteCapabilities.check()
    FileHandle.standardError.write(Data("note62d: \(sqlite)\n".utf8))
    if let path = configuration.tokenStore {
        let store = TokenStore(path: path)
        // What a crash left of an unfinished write of the store or of the first secret.
        store.removeOrphans()
        if let file = try TokenCommands.createFirstToken(store: store, configuration: configuration) {
            FileHandle.standardError.write(
                Data(
                    ("note62d: no tokens were configured: made the token 'first' (read-only MCP). Its secret is in \(file.path); "
                        + "read it, keep it safe and delete the file. More tokens: note62d tokens add\n").utf8))
        } else if let file = store.firstTokenFile {
            FileHandle.standardError.write(
                Data(
                    "note62d: the file \(file.path) still holds the secret of the first token: read it and delete it\n"
                        .utf8))
        }
    }
    let storedTokens = try configuration.tokenStore.map { try TokenStore(path: $0).load().count } ?? 0
    if configuration.tokens.isEmpty && configuration.feeds.isEmpty && storedTokens == 0 {
        FileHandle.standardError.write(
            Data("note62d: no tokens and no calendar feeds are configured, every request will be refused\n".utf8))
    }
    let server = try NoteServer(configuration: configuration)
    try await server.run()
} catch let error as SQLiteCapabilityError {
    fail("SQLite is not usable: \(error)")
} catch let error as ConfigurationError {
    fail("Configuration error: \(error)")
} catch {
    fail("Cannot start: \(error)")
}
