import SharedUI
import SwiftUI

/// The settings of the app and of the open vault (docs/09), in the groups of the Mac: Application and Vault. A sheet
/// with its own navigation; `start` opens it on one of the pages (the message that the archive is not set does).
struct SettingsSheet: View {
    enum Page: Hashable {
        case general, appearance, editor, attachments, spotlight, notifications, licenses, about, folders, protection
    }

    let session: VaultSession
    @State private var path: [Page]
    @Environment(\.dismiss) private var dismiss

    init(session: VaultSession, start: Page? = nil) {
        self.session = session
        _path = State(initialValue: start.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Application") {
                    link(.general, "General", .settings)
                    link(.appearance, "Appearance", .palette)
                    link(.editor, "Editor", .alignLeft)
                    link(.attachments, "Attachments", .attachment)
                    link(.spotlight, "Spotlight", .search)
                    link(.notifications, "Tasks", .calendarClock)
                    link(.licenses, "Licenses", .note)
                    link(.about, "About", .info)
                }
                Section {
                    link(.folders, "Folders and Roles", .folder)
                    link(.protection, "Password Protection", .lock)
                } header: {
                    Text("Vault")
                } footer: {
                    // The only copy of a vault in the app goes with the app (#1213).
                    if isOnlyInApp {
                        Text(
                            "This vault is kept only in the app. Deleting Note62 deletes it, unless you set up synchronization."
                        )
                    }
                }
            }
            .settingsPage("Settings")
            .navigationDestination(for: Page.self) { page in destination(page).flatBack() }
        }
        .environment(\.buttonsOnCard, true)
        .environment(\.closeSettings, EnvironmentAction { dismiss() })
        // On the iPad a sheet of the size of a form; the phone has it full height.
        .presentationSizing(.form)
    }

    private var isOnlyInApp: Bool {
        session.sync?.isEnabled != true && VaultContainer.app.relativePath(of: session.vault.rootURL) != nil
    }

    private func link(_ page: Page, _ title: LocalizedStringKey, _ icon: AppIcon) -> some View {
        NavigationLink(value: page) { Label(title, icon: icon) }
    }

    @ViewBuilder private func destination(_ page: Page) -> some View {
        switch page {
        case .general: GeneralSettingsPage()
        case .appearance: AppearanceSettingsPage()
        case .editor: EditorSettingsPage()
        case .attachments: AttachmentSettingsPage(session: session)
        case .spotlight: SpotlightSettingsPage(session: session)
        case .notifications: TaskNotificationSettingsPage()
        case .licenses: LicensesPage()
        case .about: AboutSettingsPage()
        case .folders: FolderRolesSettingsPage(session: session)
        case .protection: ProtectedNotesPage(session: session)
        }
    }
}

extension EnvironmentValues {
    /// Closes the whole settings sheet (`dismiss` of a pushed page only goes back).
    @Entry var closeSettings = EnvironmentAction<Void> {}
}

extension View {
    /// What the root and every page of the settings share: the background, the title and "Done".
    func settingsPage(_ title: LocalizedStringKey) -> some View {
        modifier(SettingsPage(title: title))
    }
}

private struct SettingsPage: ViewModifier {
    let title: LocalizedStringKey
    @Environment(\.closeSettings) private var close
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle(title)
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { close() } }
            }
    }
}
