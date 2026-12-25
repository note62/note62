import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit

/// The system behind ``AppIconBadge``: ``SystemBadgeCenter`` in the apps, a fake in the tests.
@MainActor
public protocol AppBadgeCenter: AnyObject {
    func authorization() async -> BadgeAuthorization
    /// Asks for the badge only, without alerts and sounds.
    func requestAuthorization() async
    func setBadge(_ count: Int) async
    /// The pending notifications of the app that do not set the badge (the reminders of tasks).
    func otherPendingCount() async -> Int
    /// Makes `days` the scheduled badge numbers: at the midnight that starts each day the badge gets its count.
    func replaceScheduled(_ days: [TaskBadgeDay]) async
}

/// The number of unfinished tasks on the icon of the app (docs/07): tasks due today or earlier in the open vault,
/// under the rules of ``DockBadgePolicy``. While the app does not run, the numbers of the coming days are scheduled in
/// advance, so midnight does not leave it wrong. On iPhone and iPad it is the whole badge; on the Mac
/// (``scheduleForDock(center:defaults:now:timeZone:)``) it plans the coming days of the Dock badge.
@MainActor
@Observable
public final class AppIconBadge {
    /// The system keeps this many pending notifications for an app (docs/07).
    static let pendingLimit = 64
    /// At most this many coming days are scheduled; the reminders of tasks leave room for at least four.
    static let dayLimit = 14

    private static let askedKey = "appIconBadgePermissionAsked"
    private static let vaultKey = "appIconBadgeVault"

    /// What the system says (after the last update or ``refreshAuthorization()``).
    public private(set) var authorization: BadgeAuthorization = .notRequested

    /// Whether the dialog of the permission may be shown now (not to an app in the background).
    @ObservationIgnored public var mayAskPermission: @MainActor () -> Bool = { true }

    @ObservationIgnored private let center: any AppBadgeCenter
    @ObservationIgnored private let defaults: UserDefaults
    /// The switch of this badge in Settings › Tasks.
    @ObservationIgnored private let isEnabled: @MainActor (UserDefaults) -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let timeZone: @MainActor () -> TimeZone
    /// The update that runs or waits last; each one follows the one before it, so an older one never ends last.
    @ObservationIgnored private var last: Task<Void, Never>?

    public init(
        center: any AppBadgeCenter, defaults: UserDefaults = .standard,
        isEnabled: @escaping @MainActor (UserDefaults) -> Bool = { TaskBadgeSettings.isAppIconEnabled($0) },
        now: @escaping @MainActor () -> Date = { Date() },
        timeZone: @escaping @MainActor () -> TimeZone = { .autoupdatingCurrent }
    ) {
        self.center = center
        self.defaults = defaults
        self.isEnabled = isEnabled
        self.now = now
        self.timeZone = timeZone
    }

    /// The plan of the coming days of the Dock badge of the Mac: the switch "Badge on the Dock icon", and no dialog of
    /// the permission, which the Dock badge asks for itself (under its own rules, with the badge of the menu bar).
    public static func scheduleForDock(
        center: any AppBadgeCenter, defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() },
        timeZone: @escaping @MainActor () -> TimeZone = { .autoupdatingCurrent }
    ) -> AppIconBadge {
        let badge = AppIconBadge(
            center: center, defaults: defaults, isEnabled: { TaskBadgeSettings.isDockEnabled($0) }, now: now,
            timeZone: timeZone)
        badge.mayAskPermission = { false }
        return badge
    }

    public func refreshAuthorization() async {
        authorization = await center.authorization()
    }

    /// The badge follows the vault the user looks at. `nil`: no vault is open, the badge goes away. A vault whose
    /// tasks are not read yet leaves the badge as it is.
    public func update(session: VaultSession?) async {
        if let session {
            defaults.set(session.vault.id.uuidString, forKey: Self.vaultKey)
        } else {
            defaults.removeObject(forKey: Self.vaultKey)
        }
        await enqueue { await self.apply(session) }
    }

    /// A change behind the back of the user (a button of a notification, the background synchronization, a window
    /// that leaves the screen): counted only when it is in the vault the badge follows, which stays the followed one.
    /// After the vault was closed no vault is followed.
    public func updateInBackground(session: VaultSession) async {
        await enqueue {
            // Asked when the turn comes: a window may have taken the badge over meanwhile.
            guard self.defaults.string(forKey: Self.vaultKey) == session.vault.id.uuidString else { return }
            await self.apply(session)
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        let previous = last
        let task = Task {
            await previous?.value
            await work()
        }
        last = task
        await task.value
    }

    private func apply(_ session: VaultSession?) async {
        // Without a vault or switched off it goes away, also when the tasks cannot be read.
        guard let session, isEnabled(defaults) else {
            await center.setBadge(0)
            await center.replaceScheduled([])
            return
        }
        guard !session.isLoading, session.indexState == .ready, let index = session.index,
            let context = TaskViewContext(now: now(), timeZone: timeZone())
        else { return }
        var upcoming = TaskQuery(view: .upcoming)
        upcoming.upcomingDays = 366
        // A failed read leaves the badge and the plan as they are.
        guard let counts = try? await index.taskCounts(context: context),
            let groups = try? await index.tasks(upcoming, context: context)
        else { return }
        let count = counts.today + counts.overdue
        let dates = groups.flatMap(\.tasks).compactMap(\.task.due?.date)
        let days = TaskBadgeForecast.days(count: count, upcoming: dates, today: context.today, limit: Self.dayLimit)
        var status = await center.authorization()
        // A number of a coming day is something to show too: without the permission it could not be scheduled.
        let asks = DockBadgePolicy.actions(
            count: max(count, days.first?.count ?? 0), authorization: status,
            alreadyAsked: defaults.bool(forKey: Self.askedKey))
        if asks == [.requestAuthorization], mayAskPermission() {
            defaults.set(true, forKey: Self.askedKey)
            await center.requestAuthorization()
            status = await center.authorization()
        }
        authorization = status
        for action in DockBadgePolicy.actions(count: count, authorization: status, alreadyAsked: true) {
            switch action {
            case .requestAuthorization: break
            case .set(let number): await center.setBadge(number)
            case .clear: await center.setBadge(0)
            }
        }
        guard status == .allowed else {
            await center.replaceScheduled([])
            return
        }
        let room = max(0, Self.pendingLimit - (await center.otherPendingCount()))
        await center.replaceScheduled(Array(days.prefix(room)))
    }
}
