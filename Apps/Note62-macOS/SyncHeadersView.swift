import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The extra HTTP headers of a WebDAV account (for a reverse proxy that wants its own header). The names are kept
/// in the account, the values in the Keychain: a stored value is never shown again.
struct SyncHeadersSection: View {
    @Bindable var model: SyncSettingsModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        Section {
            ForEach($model.headers) { $row in
                HStack {
                    TextField("Header name", text: $row.name, prompt: Text(verbatim: "X-Proxy-Token"))
                        .labelsHidden()
                    SecureField(
                        "Header value", text: $row.value,
                        prompt: model.hasStoredHeaderValue(row.name) ? Text("Stored in the Keychain") : nil
                    )
                    .labelsHidden()
                    Button("Remove") { model.removeHeader(row.id) }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
            }
            Button("Add Header") { model.addHeader() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(model.headers.count >= CustomHeaders.maximumCount)
            if let problem = model.headerProblem {
                Label(Self.text(problem), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Custom Headers")
        } footer: {
            Text(
                // swiftlint:disable:next line_length
                "For a reverse proxy that asks for its own header. The values are kept in the Keychain of this Mac, never in a file or in a log."
            )
        }
    }

    static func text(_ problem: CustomHeaders.Problem) -> LocalizedStringKey {
        switch problem {
        case .emptyName: "A header needs a name."
        case .invalidName: "A header name may contain only letters, digits and - _ . characters."
        case .forbiddenName: "This header is set by the app itself and cannot be replaced."
        case .duplicateName: "A header name is used twice."
        case .invalidValue: "A header needs a value without line breaks."
        case .tooMany: "There are too many headers."
        }
    }
}
