import AppKit
import SharedUI
import SwiftUI
import TasksKit
import UserNotifications

/// The badge on the Dock icon: the number of tasks due today or overdue in the open vault (docs/07). With several
/// windows the badge follows the vault of the window the user was in last (`ActiveSync.session`); without an open
/// vault, or with nothing due, it is cleared. The session keeps its counts fresh itself (index changes, midnight,
/// wake from sleep, a new time zone), so the badge only follows them.
///
/// The system shows an app badge only when the app has the badge permission of the notification center. The app asks
/// for it (badge only, no alerts or sounds) the first time there is a number to show, never at launch, and never
/// twice: a refusal stays (`DockBadgePolicy` decides, this type only talks to the system).
///
/// While the app does not run, the numbers of the coming days are scheduled ahead as on iPhone and iPad
/// (`AppIconBadge`), so the number also changes over midnight.
@MainActor
enum DockBadgeController {
    private static let coming = AppIconBadge.scheduleForDock(center: SystemBadgeCenter())
    private static weak var followed: VaultSession?
    private static let askedKey = "dockBadgePermissionAsked"
    private static var count = 0
    private static var counts = TaskViewCounts()
    private static var running = false
    private static var dirty = false

    static func update(session: VaultSession?) {
        followed = session
        counts = session?.taskCounts ?? TaskViewCounts()
        count = counts.today + counts.overdue
        // One pass at a time; a change that arrives meanwhile makes the pass go once more with the newest count.
        dirty = true
        guard !running else { return }
        running = true
        Task {
            while dirty {
                dirty = false
                await apply(count: count)
                // After the permission was asked for. Without a vault the plan is left to `plan(session:)`: at the
                // start of the app no vault is open yet.
                if let followed { await coming.update(session: followed) }
            }
            running = false
        }
    }

    /// Plans the numbers of the coming days again; `nil` removes them.
    static func plan(session: VaultSession?) async {
        await coming.update(session: session)
    }

    private static func apply(count: Int) async {
        let center = UNUserNotificationCenter.current()
        let defaults = UserDefaults.standard
        var current = await authorization(center)
        // The two switches in Settings › Tasks (#952): the Dock badge and the menu bar badge are independent.
        let dockEnabled = TaskBadgeSettings.isDockEnabled(defaults)
        let menuBarEnabled = TaskBadgeSettings.isMenuBarEnabled(defaults)
        // The menu bar badge needs the permission too, also with the Dock badge off.
        let menuBarWants = menuBarEnabled && CaptureDesk.isIconEnabled(defaults)
        var actions = DockBadgePolicy.actions(
            count: count, authorization: current, alreadyAsked: defaults.bool(forKey: askedKey), enabled: dockEnabled,
            menuBarWantsPermission: menuBarWants)
        // Nothing is asked after a start at login; the first window updates the badge again.
        if actions == [.requestAuthorization], BackgroundServices.shared.mayAsk {
            defaults.set(true, forKey: askedKey)
            _ = try? await center.requestAuthorization(options: [.badge])
            current = await authorization(center)
            actions = DockBadgePolicy.actions(
                count: count, authorization: current, alreadyAsked: true, enabled: dockEnabled,
                menuBarWantsPermission: menuBarWants)
        }
        // The icon in the menu bar shows the same number under the same switch (#930).
        MenuBarController.shared.setBadge(
            MenuBarTaskBadge.make(
                today: counts.today, overdue: counts.overdue, authorization: current,
                enabled: menuBarEnabled))
        for action in actions {
            switch action {
            case .requestAuthorization: break
            case .set(let number):
                try? await center.setBadgeCount(number)
                NSApp.dockTile.badgeLabel = TaskDockBadge.label(forCount: number)
            case .clear:
                try? await center.setBadgeCount(0)
                NSApp.dockTile.badgeLabel = nil
            }
        }
    }

    private static func authorization(_ center: UNUserNotificationCenter) async -> BadgeAuthorization {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied || settings.badgeSetting == .disabled { return .denied }
        return settings.badgeSetting == .enabled ? .allowed : .notRequested
    }
}

/// Keeps the Dock badge in step with the active vault of the app.
struct DockBadgeModifier: ViewModifier {
    @Environment(TaskNotificationService.self) private var notifications
    @AppStorage(TaskBadgeSettings.dockKey) private var dockBadge = TaskBadgeSettings.dockByDefault
    @AppStorage(TaskBadgeSettings.menuBarKey) private var menuBarBadge = TaskBadgeSettings.menuBarByDefault
    @AppStorage(CaptureDesk.iconEnabledKey) private var menuBarIcon = CaptureDesk.iconEnabledByDefault
    let activeSync: ActiveSync
    /// The session of the window this modifier is on: when the window goes away, the badge it showed goes with it.
    let session: VaultSession?
    /// This window shows the welcome screen: the app has no vault to open here.
    let isWelcome: Bool
    /// The window closes: whether its vault stays open in the background.
    let close: @MainActor () -> Bool

    /// Everything after which the plan of the coming days may be another, also when today's number is the same.
    private struct Plan: Equatable {
        var session: ObjectIdentifier?
        var isWelcome: Bool
        var isReady: Bool
        var indexRevision: Int?
        var dayRevision: Int?
        /// The reminders take room among the pending notifications of the app.
        var reminders: Int
    }

    private var planned: Plan {
        let followed = activeSync.session
        return Plan(
            session: followed.map(ObjectIdentifier.init), isWelcome: isWelcome,
            isReady: followed.map { !$0.isLoading && $0.indexState == .ready } ?? false,
            indexRevision: followed?.indexRevision, dayRevision: followed?.dayRevision,
            reminders: notifications.scheduled.count)
    }

    func body(content: Content) -> some View {
        content
            .onDisappear {
                // The vault in the background keeps the badge (`BackgroundServices`).
                guard !close() else { return }
                // A closed window shuts its session down, so its counts no longer change; another window that is
                // brought to the front takes the badge over (`ActiveSync`).
                if let session, activeSync.session === session {
                    DockBadgeController.update(session: nil)
                    Task { await DockBadgeController.plan(session: nil) }
                }
            }
            .task(id: planned) {
                if let followed = activeSync.session {
                    await DockBadgeController.plan(session: followed)
                } else if isWelcome {
                    await DockBadgeController.plan(session: nil)
                }
            }
            .onChange(of: activeSync.session?.taskCounts, initial: true) {
                DockBadgeController.update(session: activeSync.session)
            }
            // The user may have turned the badge on in System Settings meanwhile: read the permission again.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                DockBadgeController.update(session: activeSync.session)
            }
            // The switches in Settings › Tasks take effect at once (#952).
            .onChange(of: dockBadge) { DockBadgeController.update(session: activeSync.session) }
            .onChange(of: menuBarBadge) { DockBadgeController.update(session: activeSync.session) }
            // Turning the menu bar icon on may need the badge permission (menuBarWantsPermission).
            .onChange(of: menuBarIcon) { DockBadgeController.update(session: activeSync.session) }
            .onChange(of: activeSync.session.map(ObjectIdentifier.init)) {
                DockBadgeController.update(session: activeSync.session)
            }
    }
}
