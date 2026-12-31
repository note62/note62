import AppKit
import Observation
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The synchronization of the vault whose window is in front, for the Settings window (a scene of its own that
/// does not know the windows of the vaults). Each window tells it when its vault opens and when it comes to the front.
@MainActor
@Observable
final class ActiveSync {
    var service: SyncService?
    /// The session of the window the user was in last (`ActiveVaultPolicy`): the Security settings (docs/16) work on its lock keys.
    var session: VaultSession?
    /// The vault whose conflicts the conflict window shows: the one it was opened from, whatever is opened later.
    /// Cleared when that vault is closed.
    var conflictsSession: VaultSession?
}

// MARK: - Sync status

/// The state of synchronization (docs/09): the first item of the vault in the status bar, an icon followed by the
/// state in words. A problem is a badge. A click opens the popover with the last run, the error and the button.
struct SyncStatusItem: View {
    let indicator: SyncIndicator
    let showsText: Bool
    let action: () -> Void

    var body: some View {
        Group {
            if indicator.isProblem {
                Button(action: action) {
                    StatusProblemBadge(title: title, icon: symbol, showsText: showsText).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(title)
            } else {
                StatusItemButton(help: title, action: action) {
                    HStack(spacing: 4) {
                        Group {
                            if indicator == .syncing {
                                ProgressView().controlSize(.mini).scaleEffect(0.7)
                            } else {
                                AppIconView(symbol, size: 13)
                            }
                        }
                        .frame(width: 16)
                        if showsText { Text(title) }
                    }
                }
            }
        }
        .accessibilityLabel(Text(title))
    }

    private var symbol: AppIcon {
        switch indicator {
        case .off: .cloudOff
        case .synced: .cloudCheck
        case .syncing: .cloudSync
        case .error, .conflicts, .incomplete: .cloudAlert
        }
    }

    private var title: LocalizedStringKey {
        switch indicator {
        case .off: "Sync Off"
        case .synced: "Synchronized"
        case .syncing: "Syncing…"
        case .error: "Sync Error"
        case .conflicts: "Sync Conflicts"
        case .incomplete: "Not Fully Synchronized"
        }
    }
}

extension VaultSession {
    var syncIndicator: SyncIndicator { sync?.indicator ?? .off }
}

/// The popover of the item in the status bar.
struct SyncStatusPopover: View {
    let session: VaultSession
    let dismiss: () -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let service = session.sync {
            SyncPopover(
                service: service,
                showConflicts: {
                    active.conflictsSession = session
                    openWindow(id: WindowID.conflicts)
                }, dismiss: dismiss)
        }
    }
}

/// Opens the popover or the conflict window for `DebugSync` (Debug builds).
struct DebugSyncOpening: ViewModifier {
    let session: VaultSession
    let showPopover: () -> Void
    #if DEBUG
    @Environment(\.openWindow) private var openWindow
    @Environment(ActiveSync.self) private var active
    #endif

    func body(content: Content) -> some View {
        #if DEBUG
        content.task {
            if DebugSync.popover {
                try? await Task.sleep(for: .seconds(1.5))
                showPopover()
            }
            if DebugSync.conflicts {
                // The conflicts appear after the second run (see `DebugSync`); then the window opens.
                try? await Task.sleep(for: .seconds(18))
                active.conflictsSession = session
                openWindow(id: WindowID.conflicts)
            }
        }
        #else
        content
        #endif
    }
}

/// The popover under the item: the state, the last run, what went wrong and "Synchronize now".
struct SyncPopover: View {
    let service: SyncService
    let showConflicts: () -> Void
    let dismiss: () -> Void
    @Environment(\.openSettings) private var openSettings
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(headline).font(.headline)
            if service.account.isEnabled {
                TimelineView(.periodic(from: .now, by: 20)) { _ in details }
            } else {
                Text("Synchronization of this vault is off. Set up a WebDAV or S3 server in Settings.")
                    .foregroundStyle(.secondary)
            }
            ButtonRows {
                Button("Settings…") {
                    UserDefaults.standard.set(SettingsSection.sync.rawValue, forKey: SettingsSection.storageKey)
                    openSettings()
                    dismiss()
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            } main: {
                if service.account.isEnabled {
                    if service.failure?.kind == .suspiciousDeletion {
                        Button("Synchronize Anyway") { Task { await service.syncNow(allowMassDeletion: true) } }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                            .disabled(service.isRunning)
                    }
                    Button("Sync Now") { Task { await service.syncNow() } }
                        .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                        .keyboardShortcut(.defaultAction)
                        .disabled(service.isRunning)
                }
            }
        }
        .padding(16)
        .frame(width: 330)
    }

    private var headline: LocalizedStringKey { service.indicator.headline }

    /// Why the vault has not taken the ID its server has (#1026): links to its notes from other devices wait for it.
    private static func text(_ issue: VaultIDAdoptionIssue) -> LocalizedStringKey {
        switch issue {
        case .failed(let reason):
            "This vault could not take the ID of its server, so links to its notes may not open (\(reason)). It is tried again later."
        case .waiting(.otherWindow):
            "Links to notes wait for this vault to take the ID of its server: close its other windows."
        case .waiting(.idInUse):
            "Links to notes wait for this vault to take the ID of its server: another open vault has that ID."
        case .waiting(.unsavedText):
            "Links to notes wait for this vault to take the ID of its server: a note is not saved yet."
        case .waiting(.notRemembered), .waiting(.noWindow):
            "Links to notes wait for this vault to take the ID of its server: open it once with Open Vault."
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure = service.failure {
                SyncFailureText(failure: failure)
                if let question = service.firstSyncQuestion {
                    FirstSyncDecisionRows(question: question, service: service)
                }
                if let next = service.nextRun {
                    row("Next Attempt", Text(next, format: .relative(presentation: .named)))
                }
            }
            if service.openConflicts > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(service.openConflicts) conflicts").fontWeight(.medium)
                    Text("Compare the two versions of each note and choose which one to keep.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Resolve Conflicts…") {
                        showConflicts()
                        dismiss()
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
            if let issue = service.vaultIDAdoptionIssue {
                Label(Self.text(issue), icon: .alert)
                    .foregroundStyle(.stateWarning)
            }
            if !service.collisions.isEmpty { CollisionRows(groups: service.collisions) }
            ListingIssueRows(groups: service.listingIssueGroups, service: service)
            NotDownloadedRows(paths: service.notDownloadedFiles)
            if let last = service.lastRun {
                row("Last Sync", Text(last, format: .relative(presentation: .named)))
                if let report = service.lastReport { ReportRows(report: report) }
            } else if service.failure == nil {
                Text("The first synchronization is running.").foregroundStyle(.secondary)
            }
            row("Server", Text(serverName))
            if service.isEncrypted { row("Encryption", Text("On")) }
        }
        .font(.callout)
    }

    private var serverName: String {
        switch service.account.kind {
        case .webDAV: URL(string: service.account.webDAVURL)?.host ?? service.account.webDAVURL
        case .s3: service.account.s3Bucket + " · " + (URL(string: service.account.s3Endpoint)?.host ?? "")
        }
    }

    private func row(_ label: LocalizedStringKey, _ value: Text) -> some View {
        LabeledContent {
            value
        } label: {
            Text(label).foregroundStyle(.secondary)
        }
    }
}

extension SyncIndicator {
    var headline: LocalizedStringKey {
        switch self {
        case .off: "Synchronization Is Off"
        case .synced: "Everything Is Synchronized"
        case .syncing: "Synchronizing…"
        case .error: "Synchronization Failed"
        case .conflicts: "Conflicts Need Your Attention"
        case .incomplete: "Some Notes Are Not Synchronized"
        }
    }
}

/// The names that differ only in letter case: what they are and what to do about them.
private struct CollisionRows: View {
    let groups: [[String]]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "\(groups.reduce(0) { $0 + $1.count }) notes have names that differ only in letter case",
                icon: .alert
            )
            .fontWeight(.medium)
            .foregroundStyle(.stateWarning)
            Text(
                "These notes are skipped: a Mac treats names that differ only in letter case as one file. Rename all but one in each group."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            ForEach(groups, id: \.self) { group in
                Text(group.joined(separator: " · "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// What the last run did: only the counts that are not zero.
private struct ReportRows: View {
    let report: SyncReport

    private var isIdle: Bool {
        let lockIssues = report.lockDeferred.count + report.lockJournalFailures.count
        return report.madeNoChanges && report.failed.isEmpty && report.skipped.isEmpty && lockIssues == 0
            && report.journalIssue == nil
    }

    var body: some View {
        if isIdle {
            Text("Nothing to synchronize.").foregroundStyle(.secondary)
        }
        count("Uploaded", report.uploaded.count)
        count("Downloaded", report.downloaded.count)
        count("Deleted", report.deletedLocal.count + report.deletedRemote.count)
        count("Moved to the trash for the server's notes", report.trashedForServer.count)
        count("Merged", report.merged.count)
        count("Skipped, too large", report.skipped.count)
        count("Kept readable, waiting for protection", report.lockDeferred.count)
        count("Lock records not synchronized", report.lockJournalFailures.count)
        if let issue = report.journalIssue {
            count("Journal settings not synchronized", issue.count)
            if issue.needsServerUpdate {
                Label("The server does not accept the settings of journals. Update Note62 on the server.", icon: .alert)
                    .foregroundStyle(.stateWarning)
            }
        }
        if !report.failed.isEmpty {
            Label("\(report.failed.count) files could not be synchronized.", icon: .alert)
                .foregroundStyle(.stateWarning)
        }
    }

    @ViewBuilder private func count(_ label: LocalizedStringKey, _ value: Int) -> some View {
        if value > 0 {
            LabeledContent {
                Text(value, format: .number)
            } label: {
                Text(label).foregroundStyle(.secondary)
            }
        }
    }
}

/// An error of a run in words; the technical detail (a status code) is below, small.
struct SyncFailureText: View {
    let failure: SyncFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label {
                Text(message)
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            .fontWeight(.medium)
            if !failure.detail.isEmpty, failure.kind != .suspiciousDeletion, failure.kind != .firstSyncDecision {
                Text(failure.detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var message: LocalizedStringKey {
        switch failure.kind {
        case .notConfigured: "The synchronization is not set up completely. Test the connection in Settings."
        case .unauthorized: "The server did not accept the credentials. Check the user name and password in Settings."
        case .network: "The server cannot be reached. The next attempt follows by itself."
        case .server: "The server answered with an error. The next attempt follows by itself."
        case .suspiciousDeletion:
            "Many files are missing on one side. That looks like a failure, not a deletion, so nothing was deleted."
        case .firstSyncDecision:
            "This device and the server both hold notes. Nothing is synchronized until you choose how to join them."
        case .passwordRequired:
            "The server requires encryption. Enter the password of its vault in Settings. Your credentials and notes stay as they are."
        case .serverNotEncrypted:
            "The server no longer holds an encrypted vault. Nothing is uploaded. See Settings › Synchronization › Encryption."
        case .encryption:
            "The encrypted data on the server could not be used. Nothing was deleted. The next attempt follows by itself."
        case .other: "The synchronization failed. The next attempt follows by itself."
        }
    }
}

// MARK: - Settings

/// Settings › Synchronization (docs/09): the server, the credentials, the test and the switch of the open vault.
struct SyncSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        if let service = active.service {
            SyncSettingsForm(service: service).id(service.vault.id)
        } else {
            SettingsForm {
                Text("Open a vault to set up its synchronization.").foregroundStyle(.secondary)
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct SyncSettingsForm: View {
    let service: SyncService
    @State private var model: SyncSettingsModel
    @Environment(\.chrome) private var chrome

    init(service: SyncService) {
        self.service = service
        _model = State(initialValue: SyncSettingsModel(service: service))
    }

    var body: some View {
        @Bindable var model = model
        SettingsForm {
            if service.isEnabled { SyncStatusSection(service: service) }
            Section {
                LabeledContent("Vault", value: service.vault.name)
                LabeledContent("Server Type") {
                    AppSegmentedControl(
                        options: [(SyncAdapterKind.webDAV, Text("WebDAV")), (SyncAdapterKind.s3, Text("S3"))],
                        selection: $model.kind)
                }
                switch model.kind {
                case .webDAV: webDAVFields
                case .s3: s3Fields
                }
            } header: {
                Text("Server")
            } footer: {
                Text(
                    // swiftlint:disable:next line_length
                    "The user name and the password are kept in the Keychain of this Mac, never in a file or in a log. Locked notes are sent only as encrypted files."
                )
            }
            if model.kind == .webDAV { SyncHeadersSection(model: model) }
            Section {
                HStack {
                    Button("Test Connection") { Task { await model.test() } }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(!model.canTest || model.testState == .testing)
                    testResult
                }
            }
            SyncEncryptionSection(model: model, service: service)
            SyncEnableSection(model: model, service: service)
            if model.hasStoredSecret {
                Section {
                    Button("Remove Credentials…", role: .destructive) {
                        Task {
                            try? await service.removeCredentials()
                            await model.load()
                        }
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
        }
        .safeAreaPadding(.vertical, 4)
        .frame(maxHeight: .infinity)
        .task { await model.load() }
    }

    @ViewBuilder private var webDAVFields: some View {
        @Bindable var model = model
        TextField(
            "Address", text: $model.webDAVURL, prompt: Text(verbatim: ""))
        TextField("User", text: $model.user)
        SecureField(
            "Password", text: $model.password,
            prompt: model.hasStoredSecret ? Text("Stored in the Keychain") : nil)
    }

    @ViewBuilder private var s3Fields: some View {
        @Bindable var model = model
        TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: ""))
        TextField("Region", text: $model.s3Region, prompt: Text(verbatim: ""))
        TextField("Bucket", text: $model.s3Bucket)
        TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: ""))
        Toggle("Path-style addressing", isOn: $model.s3PathStyle)
        TextField("Access Key ID", text: $model.accessKeyID)
        SecureField(
            "Secret Access Key", text: $model.secretKey,
            prompt: model.hasStoredSecret ? Text("Stored in the Keychain") : nil)
    }

    @ViewBuilder private var testResult: some View {
        switch model.testState {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .passed(let protection):
            VStack(alignment: .leading, spacing: 2) {
                Label("The connection works.", icon: .checkCircle)
                    .foregroundStyle(.stateSuccess)
                Text(protectionText(protection)).font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let failure):
            SyncFailureText(failure: failure)
        }
    }

    private func protectionText(_ protection: SyncProtection) -> LocalizedStringKey {
        switch protection {
        case .full: "Protection against concurrent writes: yes"
        case .partial: "Protection against concurrent writes: partial. Changes are checked before every overwrite."
        case .none: "Protection against concurrent writes: no. Changes are checked before every overwrite."
        }
    }
}

struct SetupErrorText: View {
    let error: SyncSetupError

    var body: some View {
        Label {
            switch error {
            case .notConfigured: Text("The address or the bucket is not valid.")
            case .missingCredentials: Text("Enter the user name and the password.")
            case .notTested: Text("Test the connection first.")
            case .header(let problem): Text(SyncHeadersSection.text(problem))
            case .encryption(let problem): EncryptionProblemText(problem: problem)
            case .keychain(let message):
                VStack(alignment: .leading) {
                    Text("The Keychain refused to store the credentials.")
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            AppIconView(.alert).foregroundStyle(.stateWarning)
        }
    }
}
