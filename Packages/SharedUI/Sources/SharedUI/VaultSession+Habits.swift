import EditorKit
import Foundation
import IndexKit
import TasksKit
import VaultKit
import ViewsKit

// The habits of the vault (#1052): found through the index, read off the main thread and checked in their notes.

extension VaultSession {
    /// The habits in the order of the list.
    public var habits: [Habit] { enrichmentJob.habits.habits }

    /// The habits below the tasks of Today.
    public var todaysHabits: [Habit] { HabitStatus.today(habits) { $0.status } }

    /// Why the last check was not written, until ``dismissHabitFailure()``.
    public var habitFailure: TaskEditFailure? { enrichmentJob.habits.failure }

    public func dismissHabitFailure() { enrichmentJob.habits.failure = nil }

    /// False until the habits were read for the first time: until then a habit that is not listed may still come.
    var habitsAreRead: Bool { enrichmentJob.habits.isRead }

    /// Shows the detail of the habit in the middle column, in a tab like a view of tasks.
    public func showHabit(atPath path: String) { openInTab(.habit(path)) }

    /// The habit whose detail the middle column shows.
    public var shownHabitPath: String? {
        openAttachmentPath == nil ? activeTab?.view?.habitPath : nil
    }

    /// A habit the session has just written, before the index names it.
    func listNewHabit(atPath path: String, text: String) {
        let store = enrichmentJob.habits
        guard let today = habitToday, let habit = Habit(path: path, text: text, today: today),
            !store.habits.contains(where: { $0.path == path })
        else { return }
        store.generation += 1
        store.habits = (store.habits + [habit]).sorted(by: Habit.precedes)
    }

    /// The day a habit is checked for and judged on.
    var habitToday: TaskDate? { TaskDate(now(), in: .current) }

    /// Reads the habits again (after every change of the index). One read runs at a time; a change that comes
    /// meanwhile only asks the running one to read again.
    func refreshHabits() {
        guard let index else { return }
        let store = enrichmentJob.habits
        guard store.reading == nil else {
            store.readAgain = true
            return
        }
        store.reading = Task { [weak self] in
            repeat {
                guard let self, !Task.isCancelled, !isStopped else { break }
                store.readAgain = false
                await readHabits(index: index)
            } while store.readAgain
            store.reading = nil
        }
    }

    private func readHabits(index: VaultIndex) async {
        let store = enrichmentJob.habits
        let generation = store.generation
        guard let paths = try? await index.habitPaths() else { return }
        guard let today = habitToday else { return }
        let vault = vault
        // The editor has the newest text of an open note: taken here, parsed with the files off the main thread.
        let open = Dictionary(
            paths.compactMap { path in editor(holding: path).map { (path, $0.editor.text) } },
            uniquingKeysWith: { first, _ in first })
        let willParse = store.willParse
        let found = await OffMain.job {
            paths.map { path -> ParsedNote in
                guard let text = open[path] ?? (try? vault.readNote(at: path)) else {
                    return ParsedNote(path: path, readable: false, habit: nil)
                }
                willParse?()
                let habit = Habit(path: path, text: text, today: today)
                return ParsedNote(path: path, readable: true, habit: habit)
            }
        }.value
        guard generation == store.generation else {
            store.readAgain = true
            return
        }
        let previous = Dictionary(store.habits.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        // The day may have changed during the read: the states are judged by the day they are shown on.
        let shownOn = habitToday ?? today
        // A note that cannot be read now keeps what it showed.
        let habits = found.compactMap { ($0.readable ? $0.habit : previous[$0.path])?.on(shownOn) }
            .sorted(by: Habit.precedes)
        if habits != store.habits { store.habits = habits }
        if !store.isRead { store.isRead = true }
    }

    /// Today may be another day: the states are judged again, nothing is read.
    func habitDayDidChange() {
        let store = enrichmentJob.habits
        guard let today = habitToday else { return }
        let habits = store.habits.map { $0.on(today) }
        if habits != store.habits { store.habits = habits }
    }

    /// What a click on the box of a day does (today by default): a check is written at once, a removal is only
    /// asked about. Returns the question to show; ``removeHabitDay(_:)`` removes the day.
    public func toggleHabit(atPath path: String, checked: Bool, on day: TaskDate? = nil) -> HabitRemoval? {
        // A locked or moving note is refused by the write below, with its reason.
        guard !checked, !isLockedPath(path), !isHeldByMove(path) else {
            setHabit(atPath: path, checked: checked, on: day)
            return nil
        }
        let store = enrichmentJob.habits
        store.failure = nil
        guard let day = day ?? habitToday else { return nil }
        guard let text = editor(holding: path)?.editor.text ?? (try? vault.readNote(at: path)) else {
            store.failure = .unavailable
            return nil
        }
        let notes = HabitRecord(note: text).entries.filter { $0.date == day }.map(\.note)
        guard !notes.isEmpty else {
            // Removed meanwhile: there is nothing to ask about.
            refreshHabits()
            return nil
        }
        let name = store.habits.first { $0.path == path }?.name ?? Habit(path: path, text: text, today: day)?.name
        return HabitRemoval(path: path, name: name ?? path, day: day, notes: notes)
    }

    /// Removes the day after the question, only while its lines still say what the question showed.
    @discardableResult
    public func removeHabitDay(_ removal: HabitRemoval) -> Bool {
        setHabit(atPath: removal.path, checked: false, on: removal.day, expecting: removal.notes)
    }

    /// Checks or unchecks a day of a habit (today by default; never a day to come). The line of the record changes
    /// like a task in a view does: an open note in its editor (one edit that can be undone, so its unsaved changes
    /// are kept), any other note on disk, only while it is still the text that was read. A locked note is never
    /// written. `comment` follows the date of a new check. Returns whether the note holds what was asked for; if not,
    /// ``habitFailure`` says why.
    @discardableResult
    public func setHabit(
        atPath path: String, checked: Bool, on day: TaskDate? = nil, comment: String = ""
    ) -> Bool {
        setHabit(atPath: path, checked: checked, on: day, comment: comment, expecting: nil)
    }

    private func setHabit(
        atPath path: String, checked: Bool, on day: TaskDate?, comment: String = "", expecting notes: [String]?
    ) -> Bool {
        let store = enrichmentJob.habits
        store.failure = nil
        guard let today = habitToday else { return false }
        let day = day ?? today
        guard day <= today else { return false }
        guard !isLockedPath(path) else {
            store.failure = .unavailable
            return false
        }
        guard !isHeldByMove(path) else {
            store.failure = .locking
            return false
        }
        do {
            let text = try writeHabit(
                atPath: path, checked: checked, on: day, comment: comment, expecting: notes)
            store.generation += 1
            let changed = Habit(path: path, text: text, today: today)
            if let changed, let index = store.habits.firstIndex(where: { $0.path == path }) {
                store.habits[index] = changed
            }
            return true
        } catch ViewEditError.noteBeingLocked {
            store.failure = .locking
        } catch ViewEditError.stale {
            store.failure = .stale
        } catch ViewEditError.taskEditFailed(let message) {
            store.failure = .refused(message)
        } catch VaultError.conflict {
            store.failure = .stale
        } catch {
            store.failure = .unavailable
        }
        refreshHabits()
        return false
    }

    /// Returns the text of the note after the change.
    private func writeHabit(
        atPath path: String, checked: Bool, on day: TaskDate, comment: String, expecting notes: [String]?
    ) throws -> String {
        let change = { (text: String) throws -> String in
            // The note may not be a habit any more: nothing is added to it.
            guard HabitGoal.of(note: text) != nil else { throw ViewEditError.stale(path) }
            // Nothing is removed unseen: an edit or a sync may have changed the lines since the question.
            if let notes, HabitRecord(note: text).entries.filter({ $0.date == day }).map(\.note) != notes {
                throw ViewEditError.stale(path)
            }
            let updated =
                checked
                ? HabitRecord.checking(day, comment: comment, in: text) : HabitRecord.unchecking(day, in: text)
            guard let updated else { throw ViewEditError.taskEditFailed("The day could not be saved") }
            return updated
        }
        if let open = editor(holding: path) {
            let text = open.editor.text
            let updated = try change(text)
            if updated == text || open.editor.applyTextChange(to: updated) { return updated }
        }
        return try ViewEditor(vault: vault).rewrite(path, change)
    }
}

/// What a read found in one note the index names.
private struct ParsedNote: Sendable {
    let path: String
    let readable: Bool
    /// Nil also for a readable note that has no key `habit` any more.
    let habit: Habit?
}
