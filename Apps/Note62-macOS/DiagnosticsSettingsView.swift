import IndexKit
import SharedUI
import SwiftUI
import ThemeKit

/// Settings › Diagnostics (docs/09): the check of the index against the disk. The window of the vault that was in
/// front last is the one that is checked.
struct DiagnosticsSettingsView: View {
    @Environment(ActiveSync.self) private var active

    var body: some View {
        // A model per session (two windows of one vault are two sessions): the result of one vault is never shown
        // for another, and the model never keeps a session whose window has closed.
        IndexDiagnosticsPane(session: active.session)
            .id(active.session.map(ObjectIdentifier.init))
    }
}

private struct IndexDiagnosticsPane: View {
    @Environment(\.chrome) private var chrome
    @State private var model: IndexDiagnosticsModel

    init(session: VaultSession?) {
        _model = State(initialValue: IndexDiagnosticsModel(session: session))
    }

    var body: some View {
        Form {
            Section {
                intro
                HStack(spacing: 10) {
                    Button {
                        model.start()
                    } label: {
                        Label {
                            Text("Check Index Against Disk")
                        } icon: {
                            AppIconView(.refresh)
                        }
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(!model.canRun)
                    if model.isRunning {
                        ProgressView().controlSize(.small)
                        Text("Comparing the index with the disk…").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Index and Disk")
            }
            result
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var intro: some View {
        if model.state == .noVault {
            Text("Open a vault to check its index.").foregroundStyle(.secondary)
        } else {
            Text("Compares the notes in the search index with the notes found on the disk. Nothing is changed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var result: some View {
        switch model.state {
        case .failed(let message):
            Section {
                Label {
                    Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    AppIconView(.alert)
                }
                .foregroundStyle(chrome.muted)
            } header: {
                Text("The check failed")
            }
        case .finished(let comparison):
            countsSection(comparison)
            let indexOnly = comparison.indexOnly.count.formatted()
            let diskOnly = comparison.diskOnly.count.formatted()
            differences(Text("Only in the index (\(indexOnly))"), entries: model.indexOnlyShown)
            differences(Text("Only on the disk (\(diskOnly))"), entries: model.diskOnlyShown)
            if model.hiddenEntries > 0 {
                Section {
                    Text("Showing the first \(IndexDiagnosticsModel.listLimit) differences of each kind.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        default:
            EmptyView()
        }
    }

    private func countsSection(_ comparison: IndexComparison) -> some View {
        Section {
            LabeledContent("Notes in the index") { Text(comparison.indexNotes.formatted()) }
            LabeledContent("Notes on the disk") { Text(comparison.diskNotes.formatted()) }
            LabeledContent("Notes in the index in hidden folders") {
                Text(comparison.indexNotesInHiddenFolders.formatted())
            }
            if comparison.isConsistent {
                Label {
                    Text("The index and the disk have the same notes.")
                } icon: {
                    AppIconView(.checkCircle)
                }
            }
            if model.indexIsBusy {
                Text("The index is still being updated, so some differences may disappear on their own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Result")
        }
    }

    @ViewBuilder private func differences(_ header: Text, entries: [IndexComparison.Entry]) -> some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries, id: \.path) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.path).textSelection(.enabled)
                        Text(verbatim: IndexDiagnosticsText.reason(entry.reason))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                header
            }
        }
    }
}
