import AgentKit
import Foundation
import IndexKit
import MarkdownKit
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
    /// What the windows last said is on the screen. ``unknown``: none has said anything (launched in the background).
    private enum Screen: Equatable {
        case unknown
        case noVault
        case vault(UUID)
    }
    private var screen = Screen.unknown
    /// Counts the locks and moves of notes of each vault: a write asked before may have read its index as it was.
    private var changes: [UUID: Int] = [:]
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
        guard let session else {
            screen = .noVault
            return clear(folder)
        }
        screen = .vault(session.vault.id)
        // A vault that is opened again after it was removed counts again.
        removed.remove(session.vault.id)
        if let old = WidgetSnapshot.read(in: folder), old.vaultID != session.vault.id { clear(folder) }
        watch(session)
        let asked = changes[session.vault.id]
        await enqueue { await self.write(session, to: folder, asked: asked) }
    }

    /// A change while the vault is not on the screen (the background synchronization, a button of a notification):
    /// taken only for the vault the snapshot already shows.
    public func updateInBackground(session: VaultSession) async {
        guard let folder, WidgetSnapshot.read(in: folder)?.vaultID == session.vault.id else { return }
        watch(session)
        let asked = changes[session.vault.id]
        await session.waitForIndex()
        await enqueue { await self.write(session, to: folder, asked: asked) }
    }

    /// The vaults that were removed from this device.
    public func remove(vaultIDs: [UUID]) {
        removed.formUnion(vaultIDs)
        guard let folder, let old = WidgetSnapshot.read(in: folder), vaultIDs.contains(old.vaultID) else { return }
        clear(folder)
    }

    private func clear(_ folder: URL) {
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
        _ = session.observeProtection { [weak self, weak session] paths in
            guard let self, let session else { return }
            changes[vaultID, default: 0] += 1
            // The files are still plain: their stable IDs find the tasks also under an older path.
            let notes = paths.compactMap { path -> String? in
                guard let text = try? session.vault.readNote(at: path),
                    case .valid(let id) = NoteIdentity.state(in: text)
                else { return nil }
                return id
            }
            change(of: vaultID) { $0.removing(paths: Set(paths.map(VaultPath.normalized)), notes: Set(notes)) }
        }
        _ = session.observeMoves { [weak self, weak session] moves in
            guard let self, let folder, let session else { return }
            changes[vaultID, default: 0] += 1
            change(of: vaultID) { old in
                old.moving(moves.map { (VaultPath.normalized($0.from), VaultPath.normalized($0.to)) })
            }
            // What was on its way is dropped, so the tasks are read again.
            let asked = changes[vaultID]
            Task {
                await session.waitForIndex()
                await self.enqueue { await self.write(session, to: folder, asked: asked) }
            }
        }
    }

    /// Rewrites the snapshot of the vault at once.
    private func change(of vaultID: UUID, _ edit: (WidgetSnapshot) -> WidgetSnapshot) {
        guard let folder, let old = WidgetSnapshot.read(in: folder), old.vaultID == vaultID else { return }
        let new = edit(old)
        guard new != old else { return }
        // A snapshot that cannot be rewritten must not stay with what had to go.
        if (try? new.write(in: folder)) == nil { WidgetSnapshot.remove(in: folder) }
        reload()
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

    private func write(_ session: VaultSession, to folder: URL, asked: Int?) async {
        // What was written before goes as soon as its note is no plain note any more, also while the index cannot be
        // read: the sync or another app may have replaced it with a locked one.
        if !session.isStopped {
            change(of: session.vault.id) { old in
                let listed = Set(old.items.map(\.path) + old.unlisted.map(\.path) + (old.habits ?? []).map(\.path))
                let hidden = listed.filter { !Self.isPlain($0, in: session) }
                let away = hidden.filter { Self.isAway($0, in: session) }
                return old.removing(paths: hidden.subtracting(away)).unlisting(paths: away)
            }
        }
        let date = now()
        let zone = timeZone()
        guard changes[session.vault.id] == asked, !session.isStopped, !session.isLoading,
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
            let habitPaths = try? await index.habitPaths()
        else { return }
        let found = await readHabits(habitPaths, of: session, today: context.today)
        // From here on nothing waits: what is checked now still holds when the file is replaced.
        guard changes[session.vault.id] == asked, !session.isStopped, mayPublish(session.vault.id, in: folder) else {
            return
        }
        // Never a task of a locked note, also while the vault is unlocked (docs/16). The index follows the disk with
        // a delay, so the file itself is asked.
        var plain: [String: Bool] = [:]
        func isReadable(_ path: String) -> Bool {
            if let known = plain[path] { return known }
            let result = Self.isPlain(path, in: session)
            plain[path] = result
            return result
        }
        // A note that is not downloaded cannot be asked whether it is locked: nothing of it is listed, its tasks are only
        // counted, as the index knew them last.
        var away: [String: Bool] = [:]
        func isCounted(_ path: String) -> Bool {
            if isReadable(path) { return true }
            if let known = away[path] { return known }
            let result = Self.isAway(path, in: session)
            away[path] = result
            return result
        }
        // A task rescheduled between the two reads is in both: the later one holds.
        var seen: Set<String> = []
        let tasks = Array(
            (today + coming).flatMap(\.tasks).reversed()
                .filter { $0.task.due != nil && seen.insert($0.id).inserted && isCounted($0.notePath) }
                .reversed())
        let written = context.today.description
        var earlier = 0
        var days: [String: Int] = [:]
        var unlisted: [String: WidgetSnapshot.Unlisted] = [:]
        var listed: [IndexedTask] = []
        for task in tasks {
            guard let day = task.task.due?.date.description else { continue }
            if day < written { earlier += 1 } else { days[day, default: 0] += 1 }
            if listed.count < WidgetSnapshot.itemLimit, isReadable(task.notePath) {
                listed.append(task)
                continue
            }
            let key = day < written ? WidgetSnapshot.earlierKey : day
            let path = VaultPath.normalized(task.notePath)
            unlisted[path, default: .init(path: path, note: task.noteStableID, days: [:])].days[key, default: 0] += 1
        }
        let readable = found.filter { isReadable($0.habit.path) }
        let habits = Self.items(readable, from: context.today, vaultID: session.vault.id)
        let palette = colors()
        let snapshot = WidgetSnapshot(
            vaultID: session.vault.id, written: written, through: through.description,
            items: listed.compactMap { Self.item($0, vaultID: session.vault.id) },
            earlier: earlier, days: days, unlisted: unlisted.values.sorted { $0.path < $1.path }, light: palette.light,
            dark: palette.dark, habits: habits)
        // Only a change costs a reload of the widgets.
        guard snapshot != WidgetSnapshot.read(in: folder) else { return }
        // A snapshot that cannot be written must not leave an older one behind, with what may have had to go.
        if (try? snapshot.write(in: folder)) == nil { WidgetSnapshot.remove(in: folder) }
        reload()
    }

    /// Only the vault on the screen is written, and never a removed one. Before a window has said what it shows, the
    /// vault of the file is kept up to date.
    private func mayPublish(_ vaultID: UUID, in folder: URL) -> Bool {
        guard !removed.contains(vaultID) else { return false }
        switch screen {
        case .unknown: return WidgetSnapshot.read(in: folder)?.vaultID == vaultID
        case .noVault: return false
        case .vault(let shown): return shown == vaultID
        }
    }

    /// A plain note on the disk now, and not on its way to be locked. The rule is the one of the agent
    /// (`AgentNoteAccess`): the name, a `.n62lock` twin and the content of the file.
    private static func isPlain(_ path: String, in session: VaultSession) -> Bool {
        !session.vault.lockGate.isLocking(path) && session.vault.isDownloaded(path)
            && AgentNoteAccess(vault: session.vault, closesJournals: false).canUseNow(path)
    }

    /// A note that is a plain one by its name and place, and whose content is not on this device now.
    private static func isAway(_ path: String, in session: VaultSession) -> Bool {
        let folder = VaultPath.parent(of: path)
        return !session.vault.isDownloaded(path) && !session.vault.lockGate.isLocking(path)
            && !session.isInLockedFolder(folder) && !session.isProtectionUnclear(of: folder)
            && session.root.item(at: path + Vault.lockedSuffix) == nil
            && AgentNoteAccess(vault: session.vault, closesJournals: false).canUse(path)
    }

    private static func item(_ task: IndexedTask, vaultID: UUID) -> WidgetSnapshot.Item? {
        guard let due = task.task.due else { return nil }
        let link = task.noteStableID.flatMap { NoteLink(vaultID: vaultID, noteID: $0)?.urlString }
        return WidgetSnapshot.Item(
            id: task.id, text: String(task.task.text.prefix(200)), day: due.date.description,
            time: due.time.map { String(format: "%02d:%02d", $0.hour, $0.minute) },
            priority: task.task.priority?.token, isInProgress: task.task.state == .inProgress, link: link,
            path: VaultPath.normalized(task.notePath), note: task.noteStableID, line: task.line,
            source: task.task.source.count <= 1000 ? task.task.source : "")
    }
}

extension WidgetSnapshot.Colors {
    /// The colors and the lines of the icons of a theme. The widget knows by itself whether the contrast is increased.
    public init(_ active: ActiveTheme) {
        self.init(ThemePalette(active))
        let lines = active.iconLines(increaseContrast: false)
        iconLines = lines == .standard ? nil : lines.rawValue
    }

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
            priority: hex(palette.priority), success: hex(palette.success), warning: hex(palette.warning),
            overdueChip: palette.overdueChip.map { Chip(fill: hex($0.fill), label: hex($0.label)) })
    }
}
