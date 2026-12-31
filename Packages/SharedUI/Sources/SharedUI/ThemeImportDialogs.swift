import SwiftUI
import ThemeKit

/// The dialogs of installing a theme from a `.note62theme` file (docs/14): the confirmation with the facts about the
/// theme, the offer to use it at once and the error. Shown by the window that took the file from Finder and by the
/// Settings after “Import Theme…”.
private struct ThemeImportDialogs: ViewModifier {
    let importer: ThemeImportModel
    @Environment(AppearanceModel.self) private var appearance

    private var preview: ThemeImportPreview? {
        if case .confirm(let preview)? = importer.stage { preview } else { nil }
    }

    private var installed: Theme? {
        if case .offerUse(let theme)? = importer.stage { theme } else { nil }
    }

    private var failure: String? {
        if case .failed(let message)? = importer.stage { message } else { nil }
    }

    /// True while the stage is the one `matches` accepts; closing the alert ends only that stage.
    private func shown(_ matches: @escaping (ThemeImportModel.Stage) -> Bool) -> Binding<Bool> {
        Binding(
            get: { importer.stage.map(matches) ?? false },
            set: { if !$0, importer.stage.map(matches) ?? false { importer.dismiss() } })
    }

    func body(content: Content) -> some View {
        content
            .alert(
                preview.map(Self.title) ?? "", isPresented: shown { if case .confirm = $0 { true } else { false } },
                presenting: preview
            ) { preview in
                Button(preview.replacesInstalled ? "Replace" : "Install") {
                    importer.confirm(preview, appearance: appearance)
                }
                Button("Cancel", role: .cancel) {}
            } message: { preview in
                Text(Self.summary(preview))
            }
            .alert(
                installed.map { String(localized: "The theme “\($0.name)” is installed.") } ?? "",
                isPresented: shown { if case .offerUse = $0 { true } else { false } }, presenting: installed
            ) { theme in
                Button("Use Now") { importer.useNow(theme, appearance: appearance) }
                Button("Not Now", role: .cancel) {}
            } message: { _ in
                Text("Use the theme now for the appearances it defines?")
            }
            .alert(
                "The theme was not installed",
                isPresented: shown { if case .failed = $0 { true } else { false } }, presenting: failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
    }

    private static func title(_ preview: ThemeImportPreview) -> String {
        preview.replacesInstalled
            ? String(localized: "Replace the theme “\(preview.name)”?")
            : String(localized: "Install the theme “\(preview.name)”?")
    }

    /// Name, author, version, the appearances and the colors that are hard to read.
    private static func summary(_ preview: ThemeImportPreview) -> String {
        var lines: [String] = []
        if preview.replacesInstalled {
            lines.append(String(localized: "A theme with the same id is installed. Replacing it keeps your choice."))
        }
        if let author = preview.author { lines.append(String(localized: "Author: \(author)")) }
        lines.append(String(localized: "Version: \(preview.version)"))
        lines.append(appearances(of: preview))
        for appearance in Appearance.allCases {
            guard let count = preview.lowContrastPairs[appearance], count > 0 else { continue }
            lines.append(
                appearance == .light
                    ? String(localized: "Light: \(count) color pairs are below the contrast AA (4.5 : 1).")
                    : String(localized: "Dark: \(count) color pairs are below the contrast AA (4.5 : 1)."))
        }
        if let notice = preview.theme.previewCSSNotice(), let problem = preview.theme.previewCSSProblem {
            lines += [notice, problem.localizedDescription()]
        }
        return lines.joined(separator: "\n")
    }

    private static func appearances(of preview: ThemeImportPreview) -> String {
        switch (preview.supportsLight, preview.supportsDark) {
        case (true, true): String(localized: "Appearances: light and dark")
        case (true, false): String(localized: "Appearances: light only")
        default: String(localized: "Appearances: dark only")
        }
    }
}

extension View {
    /// Shows the dialogs of installing a theme driven by `importer`.
    public func themeImportDialogs(_ importer: ThemeImportModel) -> some View {
        modifier(ThemeImportDialogs(importer: importer))
    }
}
