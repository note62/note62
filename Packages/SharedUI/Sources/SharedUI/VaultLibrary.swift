import Foundation
import VaultKit

/// Keeps security-scoped access to a folder open for as long as the object lives.
public final class SecurityScope: Sendable {
    public let url: URL
    private let accessing: Bool

    public init(url: URL) {
        self.url = url
        self.accessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if accessing { url.stopAccessingSecurityScopedResource() }
    }
}

/// A vault the app remembers (the menu of vaults, restoring the last vault).
public struct RecentVault: Codable, Identifiable, Equatable, Sendable {
    /// `vaultID` from `.note62/vault.json`, so one vault is listed once even when it moves.
    public var id: UUID
    public var name: String
    /// Security-scoped bookmark of the folder.
    public var bookmark: Data
    public var lastOpened: Date

    public init(id: UUID, name: String, bookmark: Data, lastOpened: Date) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.lastOpened = lastOpened
    }
}

/// Persistence of the remembered vaults.
@MainActor
public protocol VaultStore: AnyObject {
    var recents: [RecentVault] { get set }
    var lastVaultID: UUID? { get set }
}

/// Stores the vaults in `UserDefaults` (JSON under one key).
@MainActor
public final class UserDefaultsVaultStore: VaultStore {
    private let defaults: UserDefaults
    nonisolated static let recentsKey = "vaults.recent"
    private let lastKey = "vaults.last"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var recents: [RecentVault] {
        get {
            guard let data = defaults.data(forKey: Self.recentsKey) else { return [] }
            return (try? JSONDecoder().decode([RecentVault].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.recentsKey)
        }
    }

    public var lastVaultID: UUID? {
        get { defaults.string(forKey: lastKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: lastKey) }
    }
}

/// In-memory store for tests and previews.
@MainActor
public final class InMemoryVaultStore: VaultStore {
    public var recents: [RecentVault] = []
    public var lastVaultID: UUID?

    public init() {}
}

/// The platform part of bookmark handling, replaceable in tests.
public struct BookmarkService: Sendable {
    public var make: @Sendable (URL) throws -> Data
    public var resolve: @Sendable (Data) throws -> (url: URL, isStale: Bool)
    /// ``resolve`` that asks the user for nothing and connects no disk.
    public var resolveQuietly: @Sendable (Data) throws -> (url: URL, isStale: Bool)

    public init(
        make: @escaping @Sendable (URL) throws -> Data,
        resolve: @escaping @Sendable (Data) throws -> (url: URL, isStale: Bool),
        resolveQuietly: (@Sendable (Data) throws -> (url: URL, isStale: Bool))? = nil
    ) {
        self.make = make
        self.resolve = resolve
        self.resolveQuietly = resolveQuietly ?? resolve
    }

    /// Security-scoped bookmarks through VaultKit.
    public static let live = BookmarkService(
        make: { try VaultBookmark(folder: $0).data },
        resolve: { try VaultBookmark(data: $0).resolve() },
        resolveQuietly: { try VaultBookmark(data: $0).resolve(quietly: true) }
    )
}

/// The sample note written into a newly created vault (text comes from the app's localization).
public struct WelcomeNote: Sendable, Equatable {
    public var fileName: String
    public var text: String

    public init(fileName: String, text: String) {
        self.fileName = fileName
        self.text = text
    }
}

/// Why a vault could not be opened. The app turns it into a localized message.
public enum OpenFailure: Error, Equatable, Identifiable, Sendable {
    /// The bookmark cannot be resolved (the folder was deleted, moved to another volume, access revoked).
    case bookmarkUnresolvable(name: String)
    /// The folder does not exist any more.
    case folderMissing(name: String)
    /// The folder was moved to the Trash (a bookmark follows it there); the vault is not opened from the Trash.
    case inTrash(name: String, vaultID: UUID?)
    /// The vault comes from a newer version of Note62.
    case newerFormat(name: String)
    /// `.note62/settings.json` cannot be read now, so the folders to ignore are not known.
    case settingsUnreadable(name: String)
    /// `.note62/settings.json` is damaged.
    case settingsDamaged(name: String)
    case other(name: String, message: String)

    public var id: String {
        switch self {
        case .bookmarkUnresolvable(let name): "bookmark:\(name)"
        case .folderMissing(let name): "missing:\(name)"
        case .inTrash(let name, _): "trash:\(name)"
        case .newerFormat(let name): "format:\(name)"
        case .settingsUnreadable(let name): "settings-unreadable:\(name)"
        case .settingsDamaged(let name): "settings-damaged:\(name)"
        case .other(let name, let message): "other:\(name):\(message)"
        }
    }

    public var vaultName: String {
        switch self {
        case .bookmarkUnresolvable(let name), .folderMissing(let name), .newerFormat(let name), .other(let name, _):
            name
        case .inTrash(let name, _), .settingsUnreadable(let name), .settingsDamaged(let name): name
        }
    }

    /// Whether the same folder is worth opening again without choosing it anew: a file in it can be downloaded,
    /// allowed or fixed meanwhile.
    public var canRetry: Bool {
        switch self {
        case .settingsUnreadable, .settingsDamaged: true
        default: false
        }
    }

    init(_ error: Error, name: String) {
        switch error as? VaultError {
        case .notFound?, .vaultRootChanged?: self = .folderMissing(name: name)
        case .unsupportedFormatVersion?: self = .newerFormat(name: name)
        case .unreadableSettings?, .notDownloaded("settings.json")?: self = .settingsUnreadable(name: name)
        case .damagedSettings?: self = .settingsDamaged(name: name)
        default: self = .other(name: name, message: (error as NSError).localizedDescription)
        }
    }
}
