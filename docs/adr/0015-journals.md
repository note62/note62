# ADR 0015: Journals

- Status: accepted (issue #1289). Nothing of it is implemented yet.
- Date: 2026-12-29

## Context

A vault can have several journals: a normal folder marked as a journal, an entry is one Markdown note with a date. A journal can be protected with the password of the locked notes and locks by its own time; agents never read a protected journal and read an unprotected one only when its switch is on; tasks in entries stay out of Tasks, counts and notifications. The owner's decisions are in the issue.

The design reuses what exists: the protection of folders (docs/16), the scope of task overviews (docs/07), the exclusions of agents (docs/08) and the synchronization of the lock state (docs/06, 13).

## Settings of a journal

One file per journal, `.note62/journals/<id>.json`, where `<id>` is the same hash of the folder path as for `locked-folders/`:

```json
{ "version": 1, "path": "Trip", "lockAfter": 60, "suggestions": true, "recordPlace": false, "agents": false }
```

- It is plain JSON, so every device reads it while the journal is locked. It holds no text of the user apart from the folder path, which the file names of the vault show anyway.
- The name of the journal is the name of the folder. Protection is **not** stored here: a journal is protected when its folder is (`.note62/locked-folders/`), so there is one source of truth.
- `lockAfter` is in seconds: 0, 60 or 300. Unknown keys are ignored. An unknown `version` or a file that cannot be read or understood closes agents (below).
- The type lives in VaultKit (`JournalStore`), which the app, IndexKit, AgentKit, MCPKit and note62d already use.

**Synchronization.** The files are synchronized whether lock support is on or not, by every store that carries `.note62/locked-folders/`; note62d accepts them like the other files of the lock state. Two changes of one file on two devices are merged into the more careful one (`agents` and `recordPlace` only when both say so, the shorter `lockAfter`); no conflict copy is made. A server that does not accept the path yet must not fail the run: the journals are reported as not synchronized.

**Rename, move, delete.** The app moves the mark with the folder in the same place that moves the marks of protected folders, and the trash takes it along (below). A folder renamed outside Note62 loses its mark and is a normal folder again (the protection keeps its own rules).

**Trash.** A journal that is deleted comes back as a journal with its settings, whatever brings it back (the undo, the trash of the app, `restore_from_trash` of an agent) and on every device. `Vault.moveToTrash` and `Vault.restoreFromTrash` are the only way in and out, so the rule is there:

- The mark goes with the folder into the reserved folder `.trash/.trash-journals/`, also that of a journal inside the deleted folder. The file has the format above and is named after the path the journal had. The trash is local to a device, so are these marks. What cannot be read or written, here and below (a mark, the notes of the trash that tell where an item was, the protection), stops the deletion or the restore and nothing changes.
- A synchronization deletes the files one by one; the mark goes last, here and on the server, and stays in the trash as long as something of the journal is there. An entry deleted from a journal that still exists needs no mark in the trash.
- The mark is back before the first file is. It gets the path the item is restored to, so under another name it is a journal too; a journal that was protected stays protected there. One restored entry makes the journal again and the others follow into it.
- A journal that has the name meanwhile keeps its settings. An ordinary folder of that name does not become a journal: the entry comes back into a journal beside it, `Trip (obnoveno)`. Two deleted journals of one name are restored with the more careful settings, merged as above.
- When nothing of the journal is left in the trash, its mark goes as well.
- While a journal is in the trash, agents do not see it unless its settings let them, and its tasks are in no overview. A mark there that cannot be read hides the whole trash from agents and stops the restore of what it can belong to. The entries of a protected journal stay encrypted.

Journals cannot be nested and cannot be the vault root, the trash, the archive, the templates or the folder of daily notes.

**New Journal** creates the folder in the folder for new journals: the role Journals in Folders and Roles (`newJournals` in `vault.json`, [01](../01-architektura.md#role-složek)), `Journals` without a choice (#1547; at first it was the root of the vault). Existing journals stay where they are, and a journal is one wherever its folder lies. A folder that is a journal or lies in one cannot be chosen. When the folder for new journals is a journal all the same (a journal called `Journals` from earlier, a folder that was moved), New Journal creates nothing and asks for another folder, rather than putting the journal elsewhere without a word. In the first version an existing folder cannot become a journal and a journal cannot stop being one.

## Entries

- An entry is a `.md` or `.md.n62lock` file in the journal folder or below it (not in `attachments/`) whose name starts with a date: `YYYY-MM-DD`, followed by nothing or by a space.
- New entries are named `2026-12-29.md`, then `2026-12-29 2.md`, `2026-12-29 3.md`. A protected entry therefore shows only its date in its name. No time and no title in the name.
- The date of an entry is the date in its name, the same for a locked and an open journal. Changing the date renames the file. Entries of one day are ordered by the number.
- Other files in the folder stay where they are and are not shown in the timeline.
- The place, when recorded, is the frontmatter property `place`, inside the encrypted file of a protected entry.

## Timeline

- The entries are listed from the journal folder alone (off the main thread), sorted by name. Neither the index of the whole vault nor the content of any note is needed for the list, the count or "A year ago" (names with the same month and day of earlier years).
- Text and pictures are read only for the cards on screen (`LazyVStack`). Protected ones are decrypted in memory, pictures are scaled down from the decrypted data, and nothing is cached on disk. Locking drops the caches.

## Lock of one journal

There is one password, one key and one `LockSession` per vault; a journal does not get a key of its own. The lock of a journal is a gate of the app in front of that session.

- The app keeps, per vault and shared by all windows (like `LockActivity`), which protected journals are **open**. A path in a protected journal is readable only when the session is unlocked **and** that journal is open: `session(for: path)` answers instead of `currentSession` wherever content is read to be shown, searched, exported or printed. It covers every way in: timeline, tree, search, quick switcher, links, embeds, preview.
- A protected journal asks for Face ID, Touch ID or the password every time it is closed, also when the notes are already unlocked. It unlocks the session if needed and opens only that journal: the other locked notes unlock with it (one session), other protected journals stay closed.
- A journal closes `lockAfter` seconds after it is left, that is after no window shows it or one of its entries (the 1 and 5 minutes count from then); with 0 at once. An entry that stays in the editor under a list of the iPhone, or under the page of a journal or the detail of a habit on the iPad, is not shown. While it is shown, the general lock of the notes (5 minutes without activity, background, screen lock, ⌘L) applies, and locking the session closes all journals.
- Closing follows the lock of the session: open text of the journal is saved in every window first, then its editors, previews and caches are dropped. When a save fails, the journal stays open and says so.
- Writing a new entry never needs the key: the public key is enough (docs/16), but the timeline of a locked journal shows nothing and offers to unlock.

This protects against somebody who looks at an unlocked app. It is not a second encryption layer: while the session is unlocked, its key can decrypt the journal.

**Attachments of a protected journal.** An attachment that only entries of the journal use lies in the folder of the journal and closes with it.

- When the protection is turned on, such attachments from elsewhere in the vault move into `attachments/` in the folder of the journal, where new entries keep their photos, and the app changes the links in the entries. The dialog names them.
- An attachment that a note outside the journal uses stays where it is; the journal gets its encrypted copy, or the link stays when the person chose so. Entries of two journals count as notes outside each other. When it cannot be told who uses the attachment (a part of the vault or a note cannot be read, a locked note while the notes are locked), it stays too, encrypted where it is.
- A file that a diagram includes by its path stays where it is.
- What is added to an entry of a protected journal later is stored in the journal, encrypted. A link typed by hand to a file elsewhere moves nothing until the protection is turned on again.
- Turning the protection off moves nothing back.

How the move survives an end of the app in the middle is in docs/16.

## Tasks, counts, notifications

The journal folders join `VaultIndex.overviewConditions`, the one place of docs/07, read at every query like the role "Tasks only in notes" and with no exception for a view that names the folder. That covers the sidebar counts, the task views with their kanban and calendar, notifications, widgets, habits, the tools of the agent and of MCP, and the calendar feed of note62d.

It does **not** cover the saved boards, calendars and table task counts of ViewsKit: they read tasks note by note (`tasks(inNote:)` in `ViewEngine` and `ViewData`), which bypasses the conditions on purpose and filters only the templates (`VaultIndex.templateFilter()`). That filter becomes the one for notes whose tasks stay out of ViewsKit overviews and leaves out the journal folders too; the note rows themselves stay, only their tasks and task counts do not show.

Tasks of one open entry stay visible in the entry. Tasks of protected entries are not in the index at all.

## Agents

One function in VaultKit answers which folders are **closed to agents**: every protected journal, every journal without `agents: true`, and, when a mark cannot be read, the vault as a whole for agents (as the write tools do today for protected folders). It is applied where each agent surface already decides:

| Surface | Where |
| --- | --- |
| Chat agent of the panel, attached notes, proposals | `AgentNoteAccess` (AgentKit) |
| MCP server of the app, `note62-mcp`, MCP of note62d | `NoteAccess` and `WritePolicy` (MCPKit) |
| Remote ACP agent of note62d (working copy, write back, session tools) | `ACPViewPolicy`, `ACPSessionTools` |

Closed means like an excluded folder: not listed, searched, read or written, including its `attachments/`.

**Limit:** an agent or a program that runs with the rights of the user (local ACP agents, `n62`, any editor) reads the files of an unprotected journal directly; Note62 cannot prevent that (docs/08). Only protection keeps a journal from them. The switch stays; its description says that it cannot stop programs with the rights of the user and recommends protection.

**A client with the permission "Journals: names and new entries" (#1046).** A person who adds a program of their own as a named client (docs/08), such as the Raycast extension, can allow it this permission; it is off by default. The client then learns the names of all journals and whether each is open to agents, closed or locked, and can add entries to them. It still cannot list, search, read, change or delete anything in a closed or locked journal. Without the permission, and always for the shared token of external agents, the agent in the app and note62d, everything above holds: a closed journal does not appear, takes no entry, and no answer tells that it exists.

Synchronization and WebDAV tokens are not agents: they carry the whole journal (ciphertext when protected).

## Search and Spotlight

Protected journals: nothing new, locked notes are indexed by name only and left out of Spotlight and widgets. Unprotected journals are normal folders for search, links, Spotlight and recent notes.

## App versions that do not know journals

- The journal is a normal folder with notes named by date. Nothing is lost and nothing has to be converted.
- Protection holds: an older version knows protected folders (#230) and locked notes.
- There is no own lock time (the general one applies), tasks of an unprotected journal show in Tasks, and its agents can read an unprotected journal.
- An older app does not synchronize the marks and leaves them on the server alone. An older note62d does not accept them and does not keep its agents out: the server has to be updated first.

## Photos in protected entries

Verified in the code (`main` of 29 December 2026):

| Path | State |
| --- | --- |
| Insert on iPhone and iPad (library, camera, scan, Files, paste, drop) | encrypted before writing; files are read into memory, no working copy (#1393) |
| Drawings and their unfinished drafts | encrypted; the draft stays on the device with complete file protection |
| Preview | decrypted in memory over `note62://`, `no-store`, non-persistent web data |
| Thumbnails | the attachment panel of the Mac reads the file as it is (ciphertext, no thumbnail); no thumbnail is written to disk anywhere |
| Quick Look | a locked file is never handed to it |
| Synchronization, history | `.n62lock` files travel as ciphertext; readable versions made before protection are sealed (docs/16) |
| Spotlight, widgets, agents | protected folders are left out |

Missing, needed before a protected journal is complete:

1. The editor of the Mac takes no photo or file into a protected note (docs/05); #1446 adds it and is not merged yet.
2. A picture in a locked journal is readable only up to 50 MB; a larger file is refused at insertion (stays so).
3. New code of the journal must not add readable copies: the entry file is created (encrypted) before a picture is attached to it, suggestions are read into memory, the quick-capture scan draft (`ScanDrafts`, readable with file protection) is not used for a protected entry, and timeline pictures stay in memory.

## Screens and settings

- One icon **Journals** (Lucide `book-heart`) in the ribbon of the Mac and the rail of the iPad, an item in the side menu of the iPhone.
- The list of journals has **New Journal**; the settings sheet holds the rows of the issue. Turning protection on or off runs the existing protection of the folder with its dialog, which also says that a lost password and recovery key mean a lost journal.
- **New Entry** opens an empty field. Text, place and pictures wait in it, the pictures in memory, and nothing is created before Done, or before the journal is left or closes with something in the field. The Mac, the iPhone and the iPad share the rules (`JournalEntryDraft`); the Mac never opens the editor for a photo (#1545). An entry emptied later is removed.
- Suggestions: on iPhone the Journaling Suggestions picker (the app gets only what was picked; it needs the entitlement `com.apple.developer.journal.allow`, to be verified with the signing of the public repository). None on the Mac.
- Export of a trip: the existing export of notes, joined for a journal. A protected journal can be exported as PDF after unlocking and a confirmation (docs/16), although the app refuses the export of other protected content today.

## Split into pull requests

Prerequisite: the protection of all files of a folder (#1393 part 2) is in `main`.

| # | Content | Main files | Tests |
| --- | --- | --- | --- |
| J0 | Photos and files into a protected note in the Mac editor (#1446) | `Apps/Note62-macOS` editor insertion, `SharedUI/VaultSession+LockAttachments.swift` | SharedUI: inserted file is encrypted, no readable copy, over 50 MB refused |
| J1 | Journal marks and entry names | `VaultKit/Journals/` (`JournalStore`, `JournalEntryName`), `GitIgnoreRecommendation.swift` | VaultKit: read, write, merge, damaged file, rename and delete, names and dates |
| J2 | Synchronization of the marks | `SyncKit` (`SyncedMetadata`, `SyncLocalStore`, journal path rules), `note62d/LockMetadata.swift`, docs/06, 13 | SyncKit: round trip, merge, server that refuses; note62d: accepted paths |
| J3 | Tasks and agents stay out | `IndexKit/VaultIndex+TaskScope.swift`, `ViewsKit/ViewEngine.swift`, `ViewsKit/ViewData.swift`, `AgentKit/NoteAccess.swift`, `MCPKit/NoteAccess.swift`, `NoteWriteSupport.swift`, `note62d/ACPWorkingCopy.swift`, `ACPSessionTools.swift`, docs/07, 08 | each package: counts, views, saved boards, calendars and table counts, habits; every surface refuses a closed journal |
| J4 | Lock of one journal | `SharedUI` (`VaultLockModel`, `VaultSession+Locks.swift`, journal gate), docs/16 | SharedUI: gate on every read path, timing, save before closing, two windows |
| J5 | Journal model for the UI: list, create, settings, timeline data, new entry, a year ago, rename with marks | `SharedUI/Journals/` | SharedUI: listing without reading content, lazy loading, no disk cache |
| J6 | Mac UI | `Apps/Note62-macOS/Journals/`, ribbon, `IconKit`, string catalog | build, package strings |
| J7 | iPhone and iPad UI | `Apps/Note62-iOS/Journals/`, side menu, rail, string catalog | build |
| J8 | Suggestions and place of a new entry | iOS new entry, entitlement, `Info.plist` texts | SharedUI: only picked items reach the entry, place off by default |
| J9 | Export of a journal as PDF | `SharedUI/NoteExporting.swift`, `PreviewKit` | SharedUI/PreviewKit: joined order, protected journal rule |
| J10 | User guide | `docs/pruvodce/`, `docs/prirucka/` | – |

Each is at most about 800 added lines; J5 to J7 are split further when they grow. Order: J0 and J1 first (independent), J2 to J4 after J1, J5 after J3 and J4, then J6 and J7, then J8 to J10. note62d with J2 and J3 has to be deployed before journals are used with a server.

## Decisions of the owner

Decided on 29 December 2026 (issue #1289).

1. New Journal creates the folder in the folder for new journals, `Journals` by default (changed by #1547).
2. An existing folder cannot become a journal, and a journal cannot stop being one, in the first version.
3. A protected journal asks for Face ID, Touch ID or the password every time it is closed, also when the notes are already unlocked, and closes again by its own time after it is left.
4. Unlocking a journal also unlocks the other locked notes; other protected journals stay closed.
5. The 1 and 5 minutes count from leaving the journal.
6. The switch for agents stays; its description says that it cannot stop programs with the rights of the user and recommends protection.
7. A protected journal can be exported as PDF after a confirmation.
8. New vaults from the PARA template create the folder of daily notes as "Denní poznámky" (Czech) and "Daily Notes" (English) instead of "Deník" and "Journal"; existing vaults do not change.
9. When the protection of a journal is turned on, the attachments that only its entries use move into its folder and close with it; the app changes the links. Turning the protection off moves nothing back.
