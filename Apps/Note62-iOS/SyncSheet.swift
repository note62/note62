import SharedUI
import SwiftUI
import SyncKit

/// The state of the synchronization of the open vault (docs/09): an icon in the toolbar of the first column that opens
/// the sheet with the last run, the error, "Sync Now", the conflicts and the settings.
struct SyncToolbarButton: View {
    let session: VaultSession
    @Environment(WindowSheets.self) private var sheets

    private var indicator: SyncIndicator { session.sync?.indicator ?? .off }
    /// The first run waits for the user: that is a decision to make, not an error.
    private var needsDecision: Bool { session.sync?.firstSyncQuestion != nil }

    var body: some View {
        if session.sync != nil {
            Button {
                sheets.shown = .sync
            } label: {
                if indicator == .syncing {
                    ProgressView()
                } else {
                    AppIconView(symbol)
                }
            }
            .accessibilityLabel(Text(title))
        }
    }

    private var symbol: AppIcon {
        if needsDecision { return .help }
        return switch indicator {
        case .off: .cloudOff
        case .synced: .cloudCheck
        case .syncing: .cloudSync
        case .error, .conflicts, .incomplete: .cloudAlert
        }
    }

    private var title: LocalizedStringKey {
        if needsDecision { return "Sync Needs Your Decision" }
        return switch indicator {
        case .off: "Sync Off"
        case .synced: "Synchronized"
        case .syncing: "Syncing…"
        case .error: "Sync Error"
        case .conflicts: "Sync Conflicts"
        case .incomplete: "Not Fully Synchronized"
        }
    }
}

/// The sheet of the synchronization: status first, then the conflicts and the settings one level down.
struct SyncSheet: View {
    let session: VaultSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let service = session.sync {
                SyncStatusList(session: session, service: service)
                    .navigationTitle("Synchronization")
                    .flatBar()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
            }
        }
        .environment(\.buttonsOnCard, true)
    }
}

private struct SyncStatusList: View {
    let session: VaultSession
    let service: SyncService
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            Section {
                Text(headline).font(.headline)
                if service.account.isEnabled {
                    TimelineView(.periodic(from: .now, by: 20)) { _ in details }
                } else {
                    Text("Synchronization of this vault is off. Set up a WebDAV or S3 server in the settings.")
                        .foregroundStyle(.secondary)
                }
                if service.account.isEnabled {
                    if service.failure?.kind == .suspiciousDeletion {
                        ActionButton(title: "Synchronize Anyway") {
                            Task { await service.syncNow(allowMassDeletion: true) }
                        }
                        .disabled(service.isRunning)
                    }
                    ActionButton(title: "Sync Now", kind: .primary) { Task { await service.syncNow() } }
                        .disabled(service.isRunning)
                }
            }
            if let question = service.firstSyncQuestion {
                FirstSyncDecisionSection(question: question, service: service)
            }
            if service.openConflicts > 0 {
                Section {
                    NavigationLink {
                        SyncConflictsView(session: session).flatBack()
                    } label: {
                        Label(
                            "\(service.openConflicts) conflicts",
                            icon: .syncProblem)
                    }
                } footer: {
                    Text("Compare the two versions of each note and choose which one to keep.")
                }
            } else if service.account.isEnabled {
                Section {
                    NavigationLink("Conflicts") { SyncConflictsView(session: session).flatBack() }
                }
            }
            Section {
                NavigationLink("Settings") { SyncSettingsView(service: service).flatBack() }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background)
    }

    private var headline: LocalizedStringKey {
        if service.firstSyncQuestion != nil, !service.isRunning { return "Choose How to Join the Notes" }
        return switch service.indicator {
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
                // swiftlint:disable:next line_length
                "These notes are skipped: some systems treat names that differ only in letter case as one file. Rename all but one in each group."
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

    var body: some View {
        if report.madeNoChanges && report.failed.isEmpty && report.skipped.isEmpty && report.journalIssue == nil {
            Text("Nothing to synchronize.").foregroundStyle(.secondary)
        }
        count("Uploaded", report.uploaded.count)
        count("Downloaded", report.downloaded.count)
        count("Deleted", report.deletedLocal.count + report.deletedRemote.count)
        count("Moved to the trash for the server's notes", report.trashedForServer.count)
        count("Merged", report.merged.count)
        count("Skipped, too large", report.skipped.count)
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
