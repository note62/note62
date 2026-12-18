import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A version of the form `major.minor.patch`; a pre-release (`1.2.3-beta.1`) is not a version for this purpose and
/// does not parse, so it is never offered or compared.
public struct ACPSemanticVersion: Sendable, Equatable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") { text.removeFirst() }
        // Build metadata (`+sha`) does not matter; a pre-release suffix (`-rc.1`) makes the text unusable.
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            part.isEmpty || !part.allSatisfy({ $0.isASCII && $0.isNumber }) ? nil : Int(part)
        }
        guard numbers.count == 3 else { return nil }
        major = numbers[0]
        minor = numbers[1]
        patch = numbers[2]
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Which npm package an ACP agent preset comes from, so that the application can tell the user about a newer release
/// (#813). Only the presets that are an npm package are known; a custom command, an absolute path or a remote agent
/// has no package and is never checked.
public enum ACPAgentPackages {
    /// The package of `command`, or `nil` when it is not a preset installed from npm. The command must be the
    /// preset as it is (the name, no other arguments), a changed command is the user's own.
    public static func package(for command: ACPAgentCommand) -> String? {
        guard command.arguments.isEmpty, !command.executable.contains("/") else { return nil }
        return packages[command.executable]
    }

    /// Gemini (Antigravity, `agy`) and Copilot are not npm packages of an ACP adapter, so they are not here.
    static let packages: [String: String] = [
        "claude-agent-acp": "@agentclientprotocol/claude-agent-acp",
        "codex-acp": "@agentclientprotocol/codex-acp",
    ]

    /// The command that installs the newest version.
    public static func installCommand(for package: String) -> String { "npm install -g \(package)@latest" }
}

/// What the card of the panel shows.
public struct ACPAgentUpdateNotice: Sendable, Equatable {
    public let package: String
    public let installed: String
    public let latest: String

    public init(package: String, installed: String, latest: String) {
        self.package = package
        self.installed = installed
        self.latest = latest
    }

    public var installCommand: String { ACPAgentPackages.installCommand(for: package) }
}

/// Fetches the newest version of a package from the public registry of npm.
public protocol NpmRegistryClient: Sendable {
    /// The `version` of `GET https://registry.npmjs.org/<package>/latest`, or `nil` on any failure.
    func latestVersion(of package: String) async -> String?
}

public enum NpmRegistry {
    /// The address of the newest version of a package; the `/` of a scope is escaped as the registry wants it.
    /// Nothing about the user or the vault is in the request.
    public static func latestURL(of package: String) -> URL? {
        guard package.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "@/-._".contains($0)) }) else {
            return nil
        }
        return URL(
            string: "https://registry.npmjs.org/" + package.replacingOccurrences(of: "/", with: "%2F") + "/latest")
    }

    /// The version in the answer of the registry, or `nil` for anything else.
    public static func parseLatest(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["version"] as? String
    }
}

/// The registry over the network; failures (no network, a bad answer) are `nil`.
public struct URLSessionNpmRegistry: NpmRegistryClient {
    public init() {}

    public func latestVersion(of package: String) async -> String? {
        guard let url = NpmRegistry.latestURL(of: package) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // No cookies and no cache of the shared session: the request is the same for everybody.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        guard let (data, response) = try? await URLSession(configuration: configuration).data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000
        else { return nil }
        return NpmRegistry.parseLatest(data)
    }
}

/// What is remembered between runs: when each package was last asked, the answer, and the version the user closed.
public protocol ACPAgentUpdateStorage: Sendable {
    func string(forKey key: String) -> String?
    func double(forKey key: String) -> Double?
    func set(_ value: String, forKey key: String)
    func set(_ value: Double, forKey key: String)
}

public struct UserDefaultsUpdateStorage: ACPAgentUpdateStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    public func double(forKey key: String) -> Double? { defaults.object(forKey: key) as? Double }
    public func set(_ value: String, forKey key: String) { defaults.set(value, forKey: key) }
    public func set(_ value: Double, forKey key: String) { defaults.set(value, forKey: key) }
}

/// The check for a newer version of an ACP agent: at most one request per package in 24 hours, a closed card stays
/// closed for that version.
public struct ACPAgentUpdateChecker: Sendable {
    public static let interval: TimeInterval = 24 * 60 * 60

    private let registry: any NpmRegistryClient
    private let storage: any ACPAgentUpdateStorage
    private let now: @Sendable () -> Date

    public init(
        registry: any NpmRegistryClient = URLSessionNpmRegistry(),
        storage: any ACPAgentUpdateStorage = UserDefaultsUpdateStorage(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.registry = registry
        self.storage = storage
        self.now = now
    }

    private func key(_ package: String, _ field: String) -> String { "agentUpdate.\(package).\(field)" }

    /// The notice for `command` whose agent reported `installedVersion`; `nil` when there is nothing to show (not an
    /// npm preset, not older, closed, no answer). Asks the registry only when the last answer is a day old.
    public func notice(for command: ACPAgentCommand, installedVersion: String?) async -> ACPAgentUpdateNotice? {
        guard let package = ACPAgentPackages.package(for: command), let installedVersion,
            let installed = ACPSemanticVersion(installedVersion)
        else { return nil }
        guard let latestText = await latestVersion(of: package), let latest = ACPSemanticVersion(latestText),
            installed < latest, storage.string(forKey: key(package, "dismissed")) != latestText
        else { return nil }
        return ACPAgentUpdateNotice(package: package, installed: installedVersion, latest: latestText)
    }

    /// Remembers that the user closed the card for this newest version.
    public func dismiss(_ notice: ACPAgentUpdateNotice) {
        storage.set(notice.latest, forKey: key(notice.package, "dismissed"))
    }

    private func latestVersion(of package: String) async -> String? {
        let checkedAt = storage.double(forKey: key(package, "checkedAt"))
        let current = now().timeIntervalSince1970
        if let checkedAt, current >= checkedAt, current - checkedAt < Self.interval {
            return storage.string(forKey: key(package, "latest"))
        }
        // The attempt counts even when it fails, so a broken network is not asked again on every start.
        storage.set(current, forKey: key(package, "checkedAt"))
        guard let latest = await registry.latestVersion(of: package), ACPSemanticVersion(latest) != nil else {
            return nil
        }
        storage.set(latest, forKey: key(package, "latest"))
        return latest
    }
}
