import Foundation
import IndexKit
import SwiftUI
import TasksKit
import VaultKit

/// Keeps the snapshot of the widget Today (docs/10) in the shared container. It follows the vault the person looks
/// at, as the badge of the app icon does. A build without an App Group has no folder and nothing happens.
@MainActor
public final class WidgetSnapshotWriter {
    private let folder: URL?
    private let colors: @MainActor () -> (light: WidgetSnapshot.Colors, dark: WidgetSnapshot.Colors)
    private let now: @MainActor () -> Date
    private let timeZone: @MainActor () -> TimeZone
    /// Tells the system that the widgets have to be drawn again.
    private let reload: @MainActor () -> Void
    /// The sessions whose locking is watched: any window may lock a note.
    private let watched = NSHashTable<VaultSession>.weakObjects()
    /// The vaults removed from this device: a write that was on its way must not bring them back.
    private var removed: Set<UUID> = []
    /// Counts what took tasks out of the snapshot: an update that read the index before must not write them back.
    private var removals = 0
    /// The update that runs or waits last; each one follows the one before it.
    private var last: Task<Void, Never>?

    public init(
        folder: URL?, colors: @escaping @MainActor () -> (light: WidgetSnapshot.Colors, dark: WidgetSnapshot.Colors),
        now: @escaping @MainActor () -> Date = { Date() },
        timeZone: @escaping @MainActor () -> TimeZone = { .autoupdatingCurrent },
        reload: @escaping @MainActor () -> Void
    ) {
        self.folder = folder
        self.colors = colors
        self.now = now
        self.timeZone = timeZone
        self.reload = reload
    }

    /// The vault on the screen, nil for none. A snapshot of another vault goes away at once, before the new one is
    /// read.
    public func update(session: VaultSession?) async {
        guard let folder else { return }
        guard let session else { return clear(folder) }
        // A vault that is opened again after it was removed counts again.
        removed.remove(session.vault.id)
        if let old = WidgetSnapshot.read(in: folder), old.vaultID != session.vault.id { clear(folder) }
        watch(session)
        let asked = removals
        await enqueue { await self.write(session, to: folder, asked: asked) }
    }

    /// A change while the vault is not on the screen (the background synchronization, a button of a notification):
    /// taken only for the vault the snapshot already shows.
    public func updateInBackground(session: VaultSession) async {
        guard let folder, WidgetSnapshot.read(in: folder)?.vaultID == session.vault.id else { return }
        watch(session)
        let asked = removals
        await session.waitForIndex()
        await enqueue {
            guard WidgetSnapshot.read(in: folder)?.vaultID == session.vault.id else { return }
            await self.write(session, to: folder, asked: asked)
        }
    }

    /// The vaults that were removed from this device.
    public func remove(vaultIDs: [UUID]) {
        removed.formUnion(vaultIDs)
        guard let folder, let old = WidgetSnapshot.read(in: folder), vaultIDs.contains(old.vaultID) else { return }
        clear(folder)
    }

    private func clear(_ folder: URL) {
        removals += 1
        guard WidgetSnapshot.read(in: folder) != nil else { return }
        WidgetSnapshot.remove(in: folder)
        reload()
    }

    /// The tasks of a note leave the widget before the note is encrypted, not only when the index has followed.
    private func watch(_ session: VaultSession) {
        guard !watched.contains(session) else { return }
        watched.add(session)
        let vaultID = session.vault.id
        // Never stopped: it lives as long as the session does.
        _ = session.observeProtection { [weak self] paths in
            guard let self, let folder, let old = WidgetSnapshot.read(in: folder), old.vaultID == vaultID else {
                return
            }
            removals += 1
            let new = old.removing(paths: Set(paths.map(VaultPath.normalized)))
            guard new != old else { return }
            // A snapshot that cannot be rewritten must not stay with the tasks of the note.
            if (try? new.write(in: folder)) == nil { WidgetSnapshot.remove(in: folder) }
            reload()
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

    private func write(_ session: VaultSession, to folder: URL, asked: Int) async {
        let date = now()
        let zone = timeZone()
        guard removals == asked, !removed.contains(session.vault.id), !session.isStopped, !session.isLoading,
            session.indexState == .ready,
            let index = session.index,
            let context = TaskViewContext(now: date, timeZone: zone),
            let through = context.today.adding(days: WidgetSnapshot.daysAhead)
        else { return }
        var upcoming = TaskQuery(view: .upcoming)
        upcoming.upcomingDays = WidgetSnapshot.daysAhead
        // A failed read leaves the snapshot as it is.
        guard let today = try? await index.tasks(TaskQuery(view: .today), context: context),
            let coming = try? await index.tasks(upcoming, context: context),
            removals == asked, !removed.contains(session.vault.id), !session.isStopped
        else { return }
        // Never a task of a locked note, also while the vault is unlocked (docs/16). The index follows the disk with
        // a delay, so the note has to be there as a plain file and not on its way to be locked.
        var readable: [String: Bool] = [:]
        func isReadable(_ path: String) -> Bool {
            if let known = readable[path] { return known }
            var result = !session.isLockedPath(path) && !session.vault.lockGate.isLocking(path)
            if result, let url = try? session.vault.url(for: path) {
                result = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
            } else {
                result = false
            }
            readable[path] = result
            return result
        }
        // A task rescheduled between the two reads is in both: the later one holds.
        var seen: Set<String> = []
        let tasks = Array(
            (today + coming).flatMap(\.tasks).reversed()
                .filter { $0.task.due != nil && seen.insert($0.id).inserted && isReadable($0.notePath) }
                .reversed())
        let written = context.today.description
        var earlier = 0
        var days: [String: Int] = [:]
        var unlisted: [String: [String: Int]] = [:]
        for (position, task) in tasks.enumerated() {
            guard let day = task.task.due?.date.description else { continue }
            if day < written { earlier += 1 } else { days[day, default: 0] += 1 }
            guard position >= WidgetSnapshot.itemLimit else { continue }
            let key = day < written ? WidgetSnapshot.earlierKey : day
            unlisted[VaultPath.normalized(task.notePath), default: [:]][key, default: 0] += 1
        }
        let palette = colors()
        let snapshot = WidgetSnapshot(
            vaultID: session.vault.id, written: written, through: through.description,
            items: tasks.prefix(WidgetSnapshot.itemLimit).compactMap { Self.item($0, vaultID: session.vault.id) },
            earlier: earlier, days: days, unlisted: unlisted, light: palette.light, dark: palette.dark)
        // Only a change costs a reload of the widgets.
        guard snapshot != WidgetSnapshot.read(in: folder), (try? snapshot.write(in: folder)) != nil else { return }
        reload()
    }

    private static func item(_ task: IndexedTask, vaultID: UUID) -> WidgetSnapshot.Item? {
        guard let due = task.task.due else { return nil }
        let link = task.noteStableID.flatMap { NoteLink(vaultID: vaultID, noteID: $0)?.urlString }
        return WidgetSnapshot.Item(
            id: task.id, text: String(task.task.text.prefix(200)), day: due.date.description,
            time: due.time.map { String(format: "%02d:%02d", $0.hour, $0.minute) },
            priority: task.task.priority?.token, isInProgress: task.task.state == .inProgress, link: link,
            path: VaultPath.normalized(task.notePath))
    }
}

extension WidgetSnapshot.Colors {
    /// The colors the widget takes from the window palette of a theme.
    public init(_ palette: ThemePalette) {
        func hex(_ color: Color) -> String {
            let parts = color.resolve(in: EnvironmentValues())
            func byte(_ value: Float) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
            return String(format: "#%02X%02X%02X", byte(parts.red), byte(parts.green), byte(parts.blue))
        }
        self.init(
            background: hex(palette.background), text: hex(palette.text), muted: hex(palette.muted),
            faint: hex(palette.faint), accent: hex(palette.accent), overdue: hex(palette.dangerText),
            priority: hex(palette.priority))
    }
}
