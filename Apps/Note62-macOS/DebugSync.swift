#if DEBUG
import AppKit
import Foundation
import SharedUI
import SyncKit

/// Debug builds only: `-N62DebugSync <settings|popover>` runs the synchronization against a server in memory with
/// an invented account (no network, no Keychain, nothing is stored), for the screenshots of the settings and of the
/// popover. `settings` opens the Settings window on the Synchronization tab, `popover` opens the popover of the
/// pill. `conflicts` makes two conflicts (the same line of two notes is changed here and on the server) and opens the
/// conflict window after they appear. `-N62DebugSyncOff YES` starts with the synchronization off.
@MainActor
enum DebugSync {
    static var mode: String? { UserDefaults.standard.string(forKey: "N62DebugSync") }
    static var isOn: Bool { mode != nil }
    static var popover: Bool { mode == "popover" }
    static var conflicts: Bool { mode == "conflicts" }

    static func services() -> SyncServices {
        let stores = DebugSyncStores(startsOff: UserDefaults.standard.bool(forKey: "N62DebugSyncOff"))
        let server = InMemoryRemoteServer()
        let shopping = "# Nákupní seznam\n\n- mléko\n- chleba\n- máslo\n- jablka\n"
        let weekend = "# Víkend v Brně\n\n- ubytování\n- vlak\n- návštěva Špilberku\n"
        Task {
            // Two notes of "another device": the first run downloads them.
            _ = await server.put("Nákupní seznam.md", conflicts ? shopping : "# Nákupní seznam\n\n- mléko\n- chleba\n")
            _ = await server.put("Nápady/Víkend v Brně.md", conflicts ? weekend : "# Víkend v Brně\n")
            guard conflicts, let folder = UserDefaults.standard.string(forKey: "N62OpenVault") else { return }
            // After the first run both sides change the same line: the next run finds two conflicts.
            try? await Task.sleep(for: .seconds(6))
            _ = await server.put(
                "Nákupní seznam.md", shopping.replacingOccurrences(of: "- mléko", with: "- mléko bez laktózy"))
            _ = await server.put(
                "Nápady/Víkend v Brně.md", weekend.replacingOccurrences(of: "- vlak", with: "- autobus z Prahy"))
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            try? shopping.replacingOccurrences(of: "- mléko", with: "- mléko 2 l").write(
                to: root.appendingPathComponent("Nákupní seznam.md"), atomically: true, encoding: .utf8)
            try? weekend.replacingOccurrences(of: "- vlak", with: "- vlak v 8:12").write(
                to: root.appendingPathComponent("Nápady/Víkend v Brně.md"), atomically: true, encoding: .utf8)
        }
        return SyncServices(
            accounts: stores, credentials: stores, backend: MemorySyncBackend(server: server, deviceName: "MacBook"),
            keys: InMemoryVaultKeyStore(), schedule: SyncSchedule(debounce: .seconds(3), interval: .seconds(300)))
    }

    /// Opens the Settings window on the Synchronization tab.
    static func openSettingsIfRequested() {
        guard mode == "settings" else { return }
        UserDefaults.standard.set(SettingsSection.sync.rawValue, forKey: SettingsSection.storageKey)
        Task {
            try? await Task.sleep(for: .seconds(2))
            NSApp.activate()
            let menu = NSApp.mainMenu?.items.first?.submenu
            if let menu, let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                menu.performActionForItem(at: index)
            }
        }
    }
}

/// One invented account and secret for every vault, kept in memory.
final class DebugSyncStores: SyncAccountStore, SyncCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var accounts: [UUID: SyncAccount] = [:]
    private var secrets: [UUID: SyncSecret] = [:]
    private let preset: SyncAccount?

    init(startsOff: Bool) {
        var account = SyncAccount(
            kind: .webDAV, isEnabled: !startsOff,
            webDAVURL: "https://cloud.example.org/remote.php/dav/files/jana/Poznamky/")
        if !startsOff {
            account.webDAVProfile = WebDAVServerProfile()
            account.protection = .full
            account.testedAt = Date()
        }
        preset = account
    }

    func load(vault: UUID) -> SyncAccount? {
        lock.withLock { accounts[vault] ?? preset }
    }

    func save(_ account: SyncAccount, vault: UUID) throws {
        lock.withLock { accounts[vault] = account }
    }

    func secret(for vault: UUID) async throws -> SyncSecret? {
        lock.withLock { secrets[vault] ?? .webDAV(user: "jana", password: "není-skutečné") }
    }

    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        lock.withLock { secrets[vault] = secret }
    }

    func removeSecret(for vault: UUID) async throws {
        lock.withLock { secrets[vault] = nil }
    }
}
#endif
