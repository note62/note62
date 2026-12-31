import SwiftUI
import VaultKit

/// What the dialog of the protection says about attachments, on the Mac, the iPhone and the iPad (docs/16): encrypted
/// with the note, shared ones asked about, too big ones named. Nothing for the other dialogs of ``LockFlow``.
public struct LockFlowAttachments<SharedChoice: View>: View {
    private let model: LockFlowModel
    private let sharedChoice: SharedChoice

    /// `sharedChoice`: the control for `model.sharedChoice`, shown when other notes use the attachments too.
    public init(model: LockFlowModel, @ViewBuilder sharedChoice: () -> SharedChoice) {
        self.model = model
        self.sharedChoice = sharedChoice()
    }

    public var body: some View {
        if case .lock = model.flow { content }
    }

    @ViewBuilder private var content: some View {
        // Holds the line of the counts until they are known, so that the sheet opens in its final height.
        if model.isPlanning, model.isFolder {
            Text(verbatim: " ").font(.callout).accessibilityHidden(true)
        }
        // A folder says how much is encrypted and which files are not; a note says it about its attachments.
        ForEach(model.folderNotices, id: \.self) { notice in
            Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if model.folderScope == nil, !model.plan.exclusive.isEmpty {
            Text(
                "\(model.plan.exclusive.count) attachments used only by this note will be encrypted too."
            )
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if !model.plan.shared.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "Attachments used by other notes too (\(model.plan.shared.count)): \(Self.names(model.plan.shared.map(\.path)))"
                )
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                sharedChoice.accessibilityLabel("Shared attachments")
            }
        }
        if model.folderScope == nil, !model.plan.tooLarge.isEmpty {
            Text("These attachments are over 50 MB and stay readable: \(Self.names(model.plan.tooLarge))")
                .font(.callout).foregroundStyle(.stateWarning).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The first names of a list, for a sentence.
    private static func names(_ paths: [String]) -> String {
        paths.prefix(3).map { VaultPath.name(of: $0) }.joined(separator: ", ")
    }
}

extension SharedAttachmentChoice {
    /// The text of the option in the dialog.
    public var title: String {
        switch self {
        case .copy: String(localized: "Encrypt a copy for the protected notes")
        case .keepReadable: String(localized: "Keep them readable")
        }
    }
}
