import IconKit
import IconKitUI
import SwiftUI
import VaultKit

/// The files the last run could not synchronize because they are not on this device (docs/06): information, not an
/// error. Shared by the sync popover of the Mac and the sync sheet of the iPhone; the words live in the app catalogs.
public struct NotDownloadedRows: View {
    private let list: NotDownloadedList

    public init(paths: [String]) { list = NotDownloadedList(paths: paths) }

    public var body: some View {
        if !list.names.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    HStack {
                        Text("Files not downloaded to this device")
                        Spacer()
                        Text(list.count, format: .number).foregroundStyle(.secondary)
                    }
                } icon: {
                    AppIconView(.info)
                }
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                Text("They are not synchronized yet. Once they are downloaded, they are synchronized.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ForEach(Array(list.names.enumerated()), id: \.offset) { _, name in
                    Text(name)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if list.hiddenCount > 0 {
                    Text("and \(list.hiddenCount) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The names the list shows: the first ones, and how many there are in all.
struct NotDownloadedList: Equatable {
    static let shownNames = 5

    let count: Int
    let names: [String]
    var hiddenCount: Int { count - names.count }

    init(paths: [String]) {
        count = paths.count
        // A locked note is named like in the list of conflicts: without its extensions.
        names = paths.prefix(Self.shownNames).map { path in
            let name = VaultPath.name(of: path)
            return LockedNoteName.isLocked(name) ? LockedNoteName.stem(name) : name
        }
    }
}
