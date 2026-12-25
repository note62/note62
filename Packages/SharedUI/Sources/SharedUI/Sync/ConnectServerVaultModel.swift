import Foundation
import Network
import Observation
import SyncKit
import VaultKit

/// "Connect a Vault from a Server" of the iPhone and iPad (#1214, docs/06, "Připojení vaultu ze serveru"): the name of
/// the vault, the server (``SyncSettingsModel``, the same form as the settings), the password of an encrypted one, and
/// then the download in the opened vault.
///
/// The vault is made in a hidden folder first and only gets its name when the download starts, so a setup that is
/// cancelled, fails or ends with the app leaves nothing: no folder, no account, no credentials. Nothing on the server
/// is changed (the test of the connection writes and removes its own test files).
@MainActor
@Observable
public final class ConnectServerVaultModel {
    public enum Step: Equatable, Sendable {
        /// The name and the server.
        case form
        /// The server holds an encrypted vault and this device has no key for it.
        case password
        /// The connection is expensive or constrained: whether to download.
        case confirmDownload(RemoteTotals)
        /// There is nothing to download: a new vault is the way.
        case emptyServer
        /// The vault is in its folder and synchronizes: the app opens it.
        case done(URL)
    }

    /// The folders of setups that have not finished.
    private static let stagingPrefix = ".connect-"
    /// The setups that are going on now (another window of the iPad), which no other one removes.
    private static var active: Set<String> = []

    public var name = "" { didSet { if name != oldValue { failure = nil } } }
    public var password = ""
    public var recoveryPhrase = ""
    public var usesRecoveryKey = false
    public private(set) var step = Step.form
    public private(set) var isWorking = false
    /// The form of the server; `nil` until ``prepare()``.
    public private(set) var settings: SyncSettingsModel?
    /// Why the name cannot be used or the folder could not be made.
    public private(set) var failure: String?
    /// The server could not be read after the test of the connection.
    public private(set) var connectionFailure: SyncFailure?
    /// The password or the recovery key was refused.
    public private(set) var setupError: SyncSetupError?

    @ObservationIgnored private let documents: URL
    @ObservationIgnored private let services: SyncServices
    @ObservationIgnored private let applicationSupport: URL?
    @ObservationIgnored private let isExpensive: @Sendable () async -> Bool
    @ObservationIgnored private var staging: URL?
    /// The dialog is gone; a preparation that still runs cleans up after itself.
    @ObservationIgnored private var isDiscarded = false
    /// The steps that run now, whoever started them, and the removals that wait for them.
    @ObservationIgnored private var runningSteps = 0
    @ObservationIgnored private var waitingForSteps: [CheckedContinuation<Void, Never>] = []

    public init(
        documents: URL, services: SyncServices, applicationSupport: URL?,
        isExpensive: @escaping @Sendable () async -> Bool = NetworkCost.isExpensive
    ) {
        self.documents = documents
        self.services = services
        self.applicationSupport = applicationSupport
        self.isExpensive = isExpensive
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The text under the name field.
    public var nameHint: String? {
        if let failure { return failure }
        return name.isEmpty ? nil : NewVaultNameIssue.check(name)?.message
    }

    public var canConnect: Bool {
        !isWorking && NewVaultNameIssue.check(name) == nil && settings?.canTest == true
    }

    /// Makes the hidden folder of the vault and the form of its server. Removes what an earlier setup left when the
    /// app ended in the middle of it.
    public func prepare() async {
        guard settings == nil else { return }
        await removeLeftovers()
        guard !isDiscarded else { return }
        let folder = documents.appending(path: Self.stagingPrefix + UUID().uuidString, directoryHint: .isDirectory)
        // Before the first suspension: another window that prepares meanwhile must not remove it as a leftover.
        Self.active.insert(folder.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let model = SyncSettingsModel(service: try await service(of: folder))
            await model.load()
            guard !isDiscarded, !Task.isCancelled else {
                await remove(folder)
                Self.active.remove(folder.lastPathComponent)
                return
            }
            staging = folder
            settings = model
        } catch {
            try? FileManager.default.removeItem(at: folder)
            Self.active.remove(folder.lastPathComponent)
            failure = (error as NSError).localizedDescription
        }
    }

    /// Tests the connection, looks at what the server holds and goes on to the next step.
    public func connect() async {
        guard canConnect, let settings else { return }
        guard !exists(trimmedName) else {
            failure = String(localized: "A folder or a file with this name already exists. Choose another name.")
            return
        }
        await work {
            await settings.apply(enable: false)
            guard settings.setupError == nil, case .passed = settings.testState, settings.service.account.isTested,
                !Task.isCancelled
            else { return }
            switch try await settings.service.inspectRemote() {
            case .empty: self.step = .emptyServer
            case .plainWithFiles: try await self.checkDownload()
            case .encrypted:
                // The key another device shares through iCloud Keychain: no password is asked for.
                if try await settings.service.hasUsableKey() {
                    try await self.checkDownload()
                } else {
                    self.step = .password
                }
            }
        }
    }

    /// Opens the encrypted vault with the password or the recovery key; a wrong one changes nothing.
    public func unlock() async {
        guard step == .password, !isWorking, let service = settings?.service else { return }
        await work {
            if self.usesRecoveryKey {
                try await service.unlockEncryption(recoveryPhrase: self.recoveryPhrase)
            } else {
                try await service.unlockEncryption(password: self.password)
            }
            self.password = ""
            self.recoveryPhrase = ""
            try await self.checkDownload()
        }
    }

    /// The password prompt appeared or the app came to the foreground: the shared key may have arrived.
    public func lookForSharedKey() async {
        guard step == .password, !isWorking, let service = settings?.service else { return }
        await work {
            if try await service.hasUsableKey() { try await self.checkDownload() }
        }
    }

    /// The download on an expensive connection was confirmed.
    public func confirmDownload() async {
        guard case .confirmDownload = step, !isWorking else { return }
        await work { try await self.startDownload() }
    }

    /// Removes everything the setup made, unless the vault is downloading already.
    public func discard() async {
        if case .done = step { return }
        isDiscarded = true
        // A step that runs may still save a key or the account (the lookup of the shared key is not cancelled with
        // the others): the removal comes after it.
        while runningSteps > 0 { await withCheckedContinuation { waitingForSteps.append($0) } }
        if case .done = step { return }
        settings = nil
        guard let folder = staging else { return }
        staging = nil
        await remove(folder)
        Self.active.remove(folder.lastPathComponent)
    }

    // MARK: Internals

    private func work(_ action: () async throws -> Void) async {
        isWorking = true
        runningSteps += 1
        defer {
            runningSteps -= 1
            isWorking = runningSteps > 0
            if runningSteps == 0 {
                waitingForSteps.forEach { $0.resume() }
                waitingForSteps = []
            }
        }
        connectionFailure = nil
        setupError = nil
        do {
            try await action()
        } catch let error as SyncSetupError {
            setupError = error
        } catch {
            connectionFailure = SyncFailure(error)
        }
    }

    private func checkDownload() async throws {
        guard let service = settings?.service else { return }
        let totals = try await service.remoteTotals()
        guard !Task.isCancelled, !isDiscarded else { return }
        if totals.files == 0 {
            step = .emptyServer
        } else if await isExpensive() {
            step = .confirmDownload(totals)
        } else {
            try await startDownload()
        }
    }

    /// The folder gets its name, and the account is turned on; the opened vault runs the download.
    private func startDownload() async throws {
        guard let service = settings?.service, let folder = staging, !Task.isCancelled, !isDiscarded else {
            return
        }
        let target = documents.appending(path: trimmedName, directoryHint: .isDirectory)
        guard !exists(trimmedName) else {
            failure = String(localized: "A folder or a file with this name already exists. Choose another name.")
            step = .form
            return
        }
        try await service.beginInitialDownload()
        try await service.setEnabled(true)
        // Cancelled while turning on: ``discard()`` removes everything.
        guard !Task.isCancelled, !isDiscarded else { return }
        do {
            try Vault.rename(manifestIn: folder, to: trimmedName)
            try FileManager.default.moveItem(at: folder, to: target)
        } catch {
            try await service.setEnabled(false)
            failure = (error as NSError).localizedDescription
            step = .form
            return
        }
        Self.active.remove(folder.lastPathComponent)
        staging = nil
        step = .done(target)
    }

    private func exists(_ name: String) -> Bool {
        NewVaultFileSystem.live.kind(documents.appending(path: name)) != .missing
    }

    private func service(of folder: URL) async throws -> SyncService {
        let vault = try await OffMain.job { try Vault.open(at: folder) }.value
        return SyncService(vault: vault, services: services)
    }

    private func removeLeftovers() async {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: documents.path)) ?? []
        for name in names where name.hasPrefix(Self.stagingPrefix) && !Self.active.contains(name) {
            await remove(documents.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// The credentials and the key in the Keychain, the account and the state of the vault, and its folder.
    private func remove(_ folder: URL) async {
        if let service = try? await service(of: folder) {
            try? await service.removeCredentials()
            if let applicationSupport {
                try? FileManager.default.removeItem(
                    at: VaultSupportFolders.root(applicationSupport: applicationSupport, vaultID: service.vault.id))
            }
        }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Whether the connection of the device costs money or is to be used sparingly (mobile data, Low Data Mode).
public enum NetworkCost {
    public static let isExpensive: @Sendable () async -> Bool = {
        let monitor = NWPathMonitor()
        let paths = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0.isExpensive || $0.isConstrained) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .userInitiated))
        }
        // The first path comes at once.
        for await expensive in paths { return expensive }
        return false
    }
}

extension AppModel {
    /// The model of "Connect a Vault from a Server"; `nil` without a folder for the vaults or synchronization.
    public func makeConnectServerVaultModel() -> ConnectServerVaultModel? {
        guard let container, let syncServices else { return nil }
        return ConnectServerVaultModel(
            documents: container.documents, services: syncServices, applicationSupport: applicationSupport)
    }
}
