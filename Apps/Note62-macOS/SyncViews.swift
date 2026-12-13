import AppKit
import Observation
import SharedUI
import SwiftUI
import SyncKit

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

/// Where the Settings window opens: the tab is remembered, and the top bar sets it to Synchronization before it
/// opens the window from the popover.
enum SettingsTab {
    static let storageKey = "settingsTab"
    static let general = "general"
    static let appearance = "appearance"
    static let sync = "sync"
    static let tasks = "tasks"
    static let agent = "agent"
    static let editor = "editor"
    static let vault = "vault"
    static let security = "security"
}

// MARK: - Sync status

/// The state of synchronization (docs/09): a small icon at the bottom of the sidebar until the status bar takes it
/// over. It opens the popover with the last run, the error and the button.
struct SyncPill: View {
    let session: VaultSession
    @State private var showsPopover = false
    @State private var hovering = false
    @Environment(\.openWindow) private var openWindow
    @Environment(ActiveSync.self) private var active
    @Environment(\.chrome) private var chrome
    @Environment(\.colorScheme) private var colorScheme

    private var service: SyncService? { session.sync }
    private var indicator: SyncIndicator { service?.indicator ?? .off }

    var body: some View {
        Button {
            showsPopover.toggle()
        } label: {
            Group {
                if indicator == .syncing {
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                } else {
                    Image(systemName: symbol).font(.system(size: 13, weight: .regular))
                }
            }
            .foregroundStyle(style.dot)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(.isButton)
        .popover(isPresented: $showsPopover, arrowEdge: .top) {
            if let service {
                SyncPopover(
                    service: service,
                    showConflicts: {
                        active.conflictsSession = session
                        openWindow(id: WindowID.conflicts)
                    },
                    dismiss: { showsPopover = false }
                ).solidPopover()
            }
        }
        .task {
            #if DEBUG
            if DebugSync.popover {
                try? await Task.sleep(for: .seconds(1.5))
                showsPopover = true
            }
            if DebugSync.conflicts {
                // The conflicts appear after the second run (see `DebugSync`); then the window opens.
                try? await Task.sleep(for: .seconds(18))
                active.conflictsSession = session
                openWindow(id: WindowID.conflicts)
            }
            #endif
        }
    }

    private var symbol: String {
        switch indicator {
        case .off: "icloud.slash"
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .error, .conflicts, .incomplete: "exclamationmark.icloud"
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

    private struct PillStyle {
        var dot: Color
        var background: Color
        var text: Color

        init(_ dot: Color, _ background: Color, _ text: Color) {
            self.dot = dot
            self.background = background
            self.text = text
        }
    }

    private var style: PillStyle {
        let dark = colorScheme == .dark
        switch indicator {
        case .off:
            return PillStyle(chrome.faint, chrome.control, chrome.muted)
        case .synced:
            return dark
                ? PillStyle(Color(hex: 0x3DC878), Color(hex: 0x3DC878).opacity(0.16), Color(hex: 0x8FE0AD))
                : PillStyle(Color(hex: 0x22A355), Color(hex: 0xEAF7EE), Color(hex: 0x1E6B3A))
        case .syncing:
            return PillStyle(chrome.accent, chrome.accentSoft, chrome.accentText)
        case .error:
            return PillStyle(chrome.danger, chrome.danger.opacity(dark ? 0.18 : 0.12), chrome.dangerText)
        case .conflicts, .incomplete:
            return dark
                ? PillStyle(Color(hex: 0xF0A13A), Color(hex: 0xF0A13A).opacity(0.16), Color(hex: 0xF6C57E))
                : PillStyle(Color(hex: 0xE8920E), Color(hex: 0xFFF1DB), Color(hex: 0x8A5200))
        }
    }
}

extension Color {
    fileprivate init(hex: Int) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

/// The popover under the pill: the state, the last run, what went wrong and "Synchronize now".
struct SyncPopover: View {
    let service: SyncService
    let showConflicts: () -> Void
    let dismiss: () -> Void
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(headline).font(.headline)
            if service.account.isEnabled {
                TimelineView(.periodic(from: .now, by: 20)) { _ in details }
            } else {
                Text("Synchronization of this vault is off. Set up a WebDAV or S3 server in Settings.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Settings…") {
                    UserDefaults.standard.set(SettingsTab.sync, forKey: SettingsTab.storageKey)
                    openSettings()
                    dismiss()
                }
                Spacer()
                if service.account.isEnabled {
                    if service.failure?.kind == .suspiciousDeletion {
                        Button("Synchronize Anyway") { Task { await service.syncNow(allowMassDeletion: true) } }
                            .disabled(service.isRunning)
                    }
                    Button("Sync Now") { Task { await service.syncNow() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(service.isRunning)
                }
            }
        }
        .padding(16)
        .frame(width: 330)
    }

    private var headline: LocalizedStringKey {
        switch service.indicator {
        case .off: "Synchronization Is Off"
        case .synced: "Everything Is Synchronized"
        case .syncing: "Synchronizing…"
        case .error: "Synchronization Failed"
        case .conflicts: "Conflicts Need Your Attention"
        case .incomplete: "Some Notes Are Not Synchronized"
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure = service.failure {
                SyncFailureText(failure: failure)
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
                    Button("Resolve Conflicts…") {
                        showConflicts()
                        dismiss()
                    }
                }
            }
            if !service.collisions.isEmpty { CollisionRows(groups: service.collisions) }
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

/// The names that differ only in letter case: what they are and what to do about them.
private struct CollisionRows: View {
    let groups: [[String]]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "\(groups.reduce(0) { $0 + $1.count }) notes have names that differ only in letter case",
                systemImage: "exclamationmark.triangle"
            )
            .fontWeight(.medium)
            .foregroundStyle(.orange)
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
    }

    var body: some View {
        if isIdle {
            Text("Nothing to synchronize.").foregroundStyle(.secondary)
        }
        count("Uploaded", report.uploaded.count)
        count("Downloaded", report.downloaded.count)
        count("Deleted", report.deletedLocal.count + report.deletedRemote.count)
        count("Merged", report.merged.count)
        count("Skipped, too large", report.skipped.count)
        count("Kept readable, waiting for the lock", report.lockDeferred.count)
        count("Lock records not synchronized", report.lockJournalFailures.count)
        if !report.failed.isEmpty {
            Label("\(report.failed.count) files could not be synchronized.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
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
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .fontWeight(.medium)
            if !failure.detail.isEmpty, failure.kind != .suspiciousDeletion {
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
            Form {
                Text("Open a vault to set up its synchronization.").foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .frame(height: 600)
        }
    }
}

private struct SyncSettingsForm: View {
    let service: SyncService
    @State private var model: SyncSettingsModel

    init(service: SyncService) {
        self.service = service
        _model = State(initialValue: SyncSettingsModel(service: service))
    }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Vault", value: service.vault.name)
                Picker("Server Type", selection: $model.kind) {
                    Text("WebDAV").tag(SyncAdapterKind.webDAV)
                    Text("S3").tag(SyncAdapterKind.s3)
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
                        .disabled(!model.canTest || model.testState == .testing)
                    testResult
                }
            }
            SyncEncryptionSection(model: model, service: service)
            Section {
                Toggle(
                    "Synchronize this vault",
                    isOn: Binding(
                        get: { service.isEnabled }, set: { value in Task { await model.setEnabled(value) } })
                )
                .disabled(!service.isEnabled && !model.canTest)
                if service.isEnabled && model.hasChanges {
                    Button("Apply Changes") { Task { await model.apply() } }
                }
                if let error = model.setupError { SetupErrorText(error: error) }
            } footer: {
                if !service.isEnabled {
                    Text(
                        "Turning it on tests the connection first. The first run uploads the vault and downloads what is on the server."
                    )
                }
            }
            if model.hasStoredSecret {
                Section {
                    Button("Remove Credentials…", role: .destructive) {
                        Task {
                            try? await service.removeCredentials()
                            await model.load()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .frame(height: 600)
        .task { await model.load() }
    }

    @ViewBuilder private var webDAVFields: some View {
        @Bindable var model = model
        TextField(
            "Address", text: $model.webDAVURL, prompt: Text(verbatim: "https://cloud.example.org/dav/Notes/"))
        TextField("User", text: $model.user)
        SecureField(
            "Password", text: $model.password,
            prompt: model.hasStoredSecret ? Text("Stored in the Keychain") : nil)
    }

    @ViewBuilder private var s3Fields: some View {
        @Bindable var model = model
        TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: "https://s3.example.org"))
        TextField("Region", text: $model.s3Region, prompt: Text(verbatim: "eu-central-1"))
        TextField("Bucket", text: $model.s3Bucket)
        TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: "notes"))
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
                Label("The connection works.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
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
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}
