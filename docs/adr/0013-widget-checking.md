# ADR 0013: Checking tasks and habits in a widget

- Status: accepted (issue #1354)
- Date: 2026-12-26

## Context

The widgets of #1354 check a task or a habit without opening Note62. A widget runs in an extension, a process of its own. A vault lies in the Documents folder of the app, or in a folder the person chose, which the app remembers by a bookmark (docs/10). The widget reads a small snapshot from the shared container (App Group), never the vault or the index.

## What the documentation says

- A widget's buttons and toggles run an App Intent. By default it runs in the process of the widget extension. It runs in the process of the app when it conforms to `LiveActivityIntent`, `AudioPlaybackIntent`, `ForegroundContinuableIntent` (deprecated) or `PushToTalkTransmissionIntent`, or has `openAppWhenRun` (deprecated, opens the app) ([interactivity](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)).
- From iOS 26 `supportedModes` says whether an intent runs in the background or the foreground ([supportedModes](https://developer.apple.com/documentation/appintents/appintent/supportedmodes)). From iOS 27 `allowedExecutionTargets` can restrict an intent to the main app ([execution targets](https://developer.apple.com/documentation/appintents/intentexecutiontargets)). Note62 supports iOS 26, where this does not exist.
- For `LiveActivityIntent` the system launches the app process without opening the app ([LiveActivityIntent](https://developer.apple.com/documentation/appintents/liveactivityintent)). The protocol is meant for Live Activities; using it only to get the app process is a use Apple does not describe.
- On a locked device the buttons and toggles of a widget are inactive.
- After an intent returns, the timeline of the widget is reloaded, and this reload does not count against the budget. A `Toggle` shows the new state at once, before the intent has finished.
- We found no statement on whether an intent launches an app the person closed in the app switcher.

## What the trial showed

A probe app with a large widget, outside the repository, in the iOS 27.3 simulator. UI tests tapped five buttons with the app in the background, terminated, and closed by the person (swiped away in the app switcher).

| Intent of the button | Process that ran `perform()`, in all three states |
| --- | --- |
| member of the widget target only | widget extension |
| member of both targets | widget extension |
| both targets, `supportedModes = .background` | widget extension |
| both targets, `LiveActivityIntent` | app |
| both targets, `allowedExecutionTargets = .main` (iOS 27) | app |

- An app that was not running was launched for the last two, also after the person had swiped it away. It stayed in the background (`applicationState` was background).
- In such a launch `onAppear` of the window's content ran. Code of the app that takes `onAppear` to mean "the person sees the window" is wrong there.
- The extension reloaded its timeline after every tap.

## Where the vault can be written

| Vault | App | Widget extension |
| --- | --- | --- |
| Documents of the app | yes | no: the extension has its own container |
| Folder chosen in Files (bookmark) | yes | not documented for an extension on iOS; do not rely on it |
| Shared container | yes | yes, but the vault would leave Documents and the Files app |

The simulator does not enforce the sandbox: the probe's extension wrote into the Documents folder of the app there. That says nothing about a device; the table is from the documentation and needs a check on one.

## Options

1. **A mailbox of checks.** The intent leaves one record per tap in the shared container; the app takes the records over, as it takes shared links (`ShareClipMailbox`). Works for every vault and every supported system. The note changes only when the app runs next, so other devices see the check late.
2. **The intent runs in the app** and writes the note at once. It needs a way to open the vault without a window. On iOS 27 `allowedExecutionTargets = .main` does this as documented. On iOS 26 only `LiveActivityIntent` of the tried ways does, which is meant for Live Activities.
3. **The vault moves into the shared container** and the extension writes it. Rejected: it takes the vault out of the Files app, puts a second writer beside the app and sync, and needs the index or a parser in the extension.

## Decision

Accepted by the owner as recommended below. Every tap leaves a record in the shared container and the widget shows the box checked at once. On iOS 27 the intent runs in the app in the background and writes the note right away (part 7); on iOS 26 the note is written when Note62 is opened next. `LiveActivityIntent` is not used for this.

## Recommendation

Build option 1, then option 2 for iOS 27 on top of it, with one code path: the intent always writes the record first; when it runs in the app, the app takes the record over at once. Where it runs in the extension (iOS 26), or where the vault cannot be opened then, the record waits. Do not use `LiveActivityIntent` for this: it works in the trial, but it relies on a behavior documented for another purpose.

### The record

One file per tap, published atomically like a `ShareClip`: the vault ID, the path and ID of the note, the kind (task or habit), for a task the line as the widget saw it and its number, for a habit the day, the **wanted state** (never "toggle"), and the time of the tap. The folder comes from `SharedContainer` of `VaultKit` (the sharing work, #1353). On iOS that needs the App Group of the build (`NOTE62_IOS_APP_GROUP`); a build without it has no widget data.

`SharedContainer.write` protects a file completely, so it cannot be read while the device is locked. The snapshot of a widget has to be readable then: write it with "complete until first user authentication" instead, and the records too, so that the app can take them over in the background.

### What the widget shows

The provider draws the snapshot with the waiting records over it: the box is checked and marked as not yet written. The app removes a record only after the note was written (or the record was refused), then writes a new snapshot and reloads the timelines. A refused record shows on the next snapshot as an unchecked box; the app says why.

### Conflicts

The app applies a record with the code of the views (`toggleTask`, `setHabit`):

| Case | Behavior |
| --- | --- |
| The note is open with unsaved text | one undoable edit in the editor; the unsaved text stays |
| The line moved | found again by its block ID or its text; ambiguous or gone: nothing is written |
| The same check twice | the wanted state is already there: nothing is written |
| Recurring task checked twice | the second record finds the line done: no second occurrence |
| Sync changed the note | written only while the text is the one that was read, otherwise read again |
| The note was locked in between | refused; a locked note is never written |
| Locked device | the buttons are inactive (documentation); see the file protection above |

## Refresh, midnight and size

- The budget of a widget that is looked at often is typically 40 to 70 reloads a day; timeline entries should be at least about 5 minutes apart. Reloads while the app is in the foreground and after an intent do not count ([keeping a widget up to date](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)).
- Midnight: the snapshot carries the tasks of the next days too, and the timeline has an entry at each following midnight, so "today" and "overdue" change without the app.
- The snapshot holds what a widget can show and a count of the rest, for example at most 50 tasks and 20 habits (an estimate of less than 20 KB). No limit of the extension's memory is documented.
- No task or habit of a locked note is ever in the snapshot. Texts on the lock screen are marked privacy sensitive.

## Habits

The same record with a day instead of a line. The app writes one line in the record of the habit; checking a checked day changes nothing. A tap before midnight taken over after it keeps the day of the tap.

## macOS

The widget extension is sandboxed; the App Group identifier carries the team prefix ([app groups](https://developer.apple.com/documentation/xcode/configuring-app-groups)). The direct version of the app is not sandboxed but can use the same group. The app usually runs, so records are taken over at once.

## Quick buttons

- A widget opens the app with `Link` or `widgetURL`. The app understands only `note62://open?vault=…&note=…` now.
- New note, new task and scan exist as items of the app icon menu (`HomeScreenAction`), not as links. A link for them needs a new host in the URL handling, roughly 80 lines with tests.
- A control for Control Center, the Lock Screen and the Action button is a `ControlWidgetButton` whose intent belongs to both targets ([controls](https://developer.apple.com/documentation/widgetkit/creating-controls-to-perform-actions-across-the-system)). Roughly 80 lines more. Its icon has to be a symbol image, so the Lucide icons (ADR 0011) need custom symbols.

## Verification

Verified in the iOS 27.3 simulator: the table and the list in "What the trial showed".

Not verified:

- any real device, and iOS 26 (the installed older simulator cannot run the probe);
- the sandbox, a folder chosen by a bookmark, data protection and a locked device, which the simulator does not enforce;
- how much time a launch in the background gets, and opening a vault without a window in Note62;
- the Mac;
- widgets after a restart of the device and in Low Power Mode.

The rest comes from the documentation or from reading the code of Note62.

## Parts to build

| Part | Content | Lines, roughly |
| --- | --- | --- |
| 1 | snapshot written by the app, widget target, Today (read only) | 700 |
| 2 | the mailbox of checks, intent, taking over, checking in Today | 500 |
| 3 | Habits | 350 |
| 4 | quick buttons with their links, the control | 300 |
| 5 | lock screen | 200 |
| 6 | the Mac | 300 |
| 7 | the intent in the app on iOS 27 (option 2), opening the vault without a window | 300 |
