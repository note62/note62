import AgentKit
import SharedUI
import SwiftUI

// What iOS shows of the changes of a remote agent (docs/08, "Vzdálený agent v panelu"): the same messages as on the Mac.

/// Files that changed during the turn of a remote agent without Note62 seeing a proposal.
struct AgentExternalChangesView: View {
    let paths: [String]
    let rescan: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Changed without your approval", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            Text("The agent changed these files with its own tools, not through Note62. Check them in the notes.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                Text(path).font(.footnote).lineLimit(2).truncationMode(.middle)
            }
            if rescan {
                Text("The list may be incomplete: more files could have changed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

/// Writes of a remote agent that the vault did not take, because the vault changed meanwhile (docs/08). Nothing was
/// overwritten.
struct AgentRemoteConflictsView: View {
    let conflicts: [AgentRemoteConflict]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Not applied: the note changed meanwhile", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            Text(
                """
                The agent's change was not written because the note in the vault changed in the meantime. \
                Nothing was overwritten.
                """
            )
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(conflicts, id: \.path) { conflict in
                VStack(alignment: .leading, spacing: 2) {
                    Text(conflict.path).font(.footnote).lineLimit(2).truncationMode(.middle)
                    if let copy = conflict.copy {
                        Text("Agent's version, saved when the session ends: \(copy)")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if conflict.deleted {
                        Text("The agent wanted to delete this note. It was not deleted.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("The note keeps the vault's version.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
