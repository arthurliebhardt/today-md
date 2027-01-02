# Today MD for macOS

## Build and open the app

The app runs on Apple silicon and Intel Macs with macOS 14.4 or later. Liquid
Glass appears on macOS 26. Earlier versions use the standard blurred material.
To build it, use an Apple silicon Mac and Xcode or Command Line Tools with the
macOS 26 SDK. Run these commands from the repository root.

```sh
pnpm dev:blood
```

To build without opening a window, run `pnpm build:blood` (or
`bash apps/blood/scripts/build.sh` without pnpm). The build script signs
the bundle locally and writes `Today MD.app` and `Today-MD-Blood.zip` to
`apps/blood/dist/`.
Set `TODAY_MD_ARCHS=arm64` to build only for Apple silicon. See
[Release the app](#release-the-app) for signed downloads.

The build uses [Blood 0.0.25](https://github.com/anomalyco/blood/releases/tag/v0.0.25).
The [compiler wrapper](scripts/blood.sh) first checks the checkout and your
`PATH`. If needed, it downloads and verifies the Apple silicon archive.
The built app runs without the compiler.

## Plan and document work in Workspace

Workspace is the first view on a new Mac. It keeps a daily list beside a page
for the selected task. Press **⌘4** or click the first view button to open it.
Board, List and Planner show the same tasks, and the app remembers your choice.

| Workspace | Board |
| --- | --- |
| Up next, Later | Today |
| This Week | This Week |
| Backlog, Inbox | Backlog |

1. Press **N** and type a title, or paste several titles with one per line.
2. End a title with details if you like, as in `Review copy 20m #Work @next`.
   `#Work` is an existing list. Use hyphens for spaces, as in `#Web-Design`.
   Destinations are `@next`, `@later`, `@week`, `@backlog` and `@inbox`.
   Anything the app doesn't recognize stays in the title.
3. Press **Return** to keep adding, or **Shift-Return** to write notes.
4. Press **L** and type an update. **Return** adds it to the task's work log
   with the time. Click an update to correct it.
5. Select a sentence in the note and press **⇧⌘Return** to create a follow-up
   in **Inbox**. It links back to the original task.

New tasks on the Today page start in **Later**. Press **P** to move a task
between **Up next** and **Later**, or drag it. **J** and **K** move through the
list. Press **⌘/** for all shortcuts. **Escape** leaves a text field first, so
the single-key shortcuts work again.

**Logbook** lists updates and completed tasks by day. Tasks completed before
this version have no recorded time and appear under **Earlier completions**.
Drag the divider to resize the list. Click the arrows above a task to hide the
list while you write.

The work log is a `## Work log` section at the end of the Markdown note.

![Workspace view with daily task list and task page](https://github.com/user-attachments/assets/d8000d54-0fdc-4e2f-8703-436342815736)

## Capture a task from another app

Keep Today MD running and press **⇧⌘-** (Shift-Command-Minus) to open Quick
Add. Type a title, optionally pick a list, and press **Return** to add it
to Today. **Escape** cancels the draft. Click elsewhere to keep the draft
for the next time you open Quick Add.

You can also pause the pointer at the top center of the screen. The panel
previews there without taking keyboard focus. Click the field to type, or
move away to hide it.

Click the **circled checkmark** in the menu bar to see up to six open Today
tasks. Click a circle to finish a task or its title to open its details.
Choose a list and press **Return** to add tasks in succession.

**Settings > Menu Bar & Quick Add** controls the menu bar item, shortcut
and top-edge preview separately. If another app has the shortcut, release
it there and switch the shortcut off and on in Today MD. You can always
choose **File > Quick Add…**. With the menu bar item enabled, **⌘W** closes
the board and keeps capture available. **⌘Q** quits the app.

## Plan your day

- Click **+** or **Add task** in a lane, type the title and press **Return**.
  Switching tasks saves a nonempty title. **Escape** cancels it.
  To add notes first, click **Open full editor** or
  press **⌘N** while typing. The title, lane and list carry over.
- Click **New Task** or press **Command-N** to start with the full editor.
  Press Tab to move from the title to notes. Press **Command-Return** to
  add the task or **Escape** to cancel.
- Drag a task to another lane, above another card, or onto a list. A
  right-click opens the task menu. A click opens the editor.
- Star a task to show its next two open checklist items on the board.
  Checking one edits the matching line in the Markdown note.
- Press **Command-F** to search titles, notes, steps, and list names across
  all tasks, including completed tasks. Search ignores case and accents.
  Terms can match different fields on the same task. Title matches come
  first, followed by other matches in board order. Results highlight the
  matching text and show up to three lines from the note. Press **Return**
  to open the first result. **Escape** closes the editor before clearing
  the search.
- Use **Command-1** for the board, **Command-2** for the list,
  **Command-T** for today, and **Command-0** for all open tasks.
  In a narrow window, the sidebar button opens the navigation menu.
- Press **Command-Shift-N** to create a list. Use the pencil next to the list
  title to rename it or change its icon and color. Deleting a list moves its
  tasks to **No List**.
- Press **Command-Z** to undo a change or **Command-Shift-Z** to redo it.
  The text editor has its own undo history.
- Press **Command-/** or click the question mark in the sidebar for the
  keyboard shortcuts.

The first launch includes sample tasks. **Settings > Remove Sample Tasks…**
keeps tasks you created or changed. Settings also lets you switch between
system, light, and dark appearance.

![Today MD board in light mode](https://github.com/user-attachments/assets/b4b25303-8a75-40ab-87e6-1fa3bb6f6149)

## Focus on Today

Click a lane title to focus it. **Command-N** adds a task to that lane.
Click **Focus Today** or press **⇧⌘F** to collapse This Week and Backlog
on the board. Click a collapsed lane to expand it or drop tasks onto it
while it stays closed. You can also collapse each lane separately with
its double chevron. **Show all lanes** restores both columns. The board
remembers which columns you collapsed. Search still includes those tasks.

## Work with several tasks

Click **Done** at the bottom of a lane to show or hide its completed tasks.
Drag a card onto **Done** to finish it in that lane. Click a completed
task's checkmark to reopen it.

- **Shift-click** selects a range. **Command-click** adds or removes a
  card from the selection, including cards in other lanes.
- On the board, **Command-A** selects the focused lane, including completed
  tasks only when **Done** is expanded. In a list or search, it selects all
  results. While typing, it selects text.
- Drag any selected card to move the group. You can also use **Move…** or
  **List…** in the side panel. Narrow windows put the actions below the
  board so you can keep selecting cards.
- Press **Command-Shift-D** to finish the selection or **Delete** to request
  deletion. Each batch change takes one **Command-Z** to undo.

## Plan a week

Press **⌘3** or click the calendar beside the board and list buttons.
The planner shows Monday through Sunday. Drag a task from the left onto a
day and time. A new block reserves the task's estimate, or the default length if it
has none. Drag the middle of a block to move it, or drag either edge
to change its length. The grid snaps to 15 minutes. Press **Escape** during
a block drag to cancel it. **⌘Z** and **⇧⌘Z** undo and redo a saved change.

![A week of tasks with adjustable time blocks](https://github.com/user-attachments/assets/2c6a62de-7722-4f5d-9c48-90fa88d7ae96)

- Double-click an empty time, click a date, or choose **New time block** to
  create a scheduled task. Click an existing block to edit its exact date,
  start time and duration. Times use the Mac’s current time zone.
- Click **Schedule** in task details or press **⇧⌘B**. **Next free** looks
  for an opening between 08:00 and 20:00 over the next 14 days. The search
  starts at the entered time or the current time, whichever is later. It
  considers existing blocks and busy events in visible calendars.
- Use **⌘[** and **⌘]** to change weeks. **⇧⌘T** returns to the current
  week. Click the task shelf button to give the grid more space.
- To keep the board visible, press **⇧⌘W** to open **Week**. Its seven-day
  agenda starts today. Drop a task on a day to find a free time there. On
  narrow windows a compact task list appears beside the agenda.

![Upcoming week beside the task board](https://github.com/user-attachments/assets/700e2676-d0f3-4ddc-af1a-34ab12fce768)

Each task has one time block. Scheduling for today moves the task to
**Today**. Tomorrow and other days this week use **This Week**. Later
dates use **Backlog**. Open tasks move into Today when their date arrives.
Moving a task to another lane by hand clears the block. **Remove block**
keeps the task and its notes.

### Connect macOS Calendar

The default destination, **Today MD only**, works offline. A local block
is saved in the JSON workspace and that task’s Markdown file.

1. Choose **View > Calendar Settings…** or **Settings > Calendar** and click **Connect macOS Calendar**.
   Allow [Calendar access](https://developer.apple.com/documentation/eventkit/accessing-the-event-store)
   to show meetings and edit linked time blocks.
   A new event includes the task's list, lane and note.
2. Select the calendars to display. In **New time blocks**, choose a
   writable calendar if you want new blocks to appear in Calendar too.
   Set the default length to 30, 60, 90 or 120 minutes.
3. Use the calendar picker on an individual block to override the default.
   Changing the default leaves existing blocks where they are.

Existing meetings open for inspection. You can see their time, location,
calendar and web link when available. Today MD edits only the events it
linked to this workspace. Changes to a linked title or time in Calendar
can update the task. If you delete an event in Calendar, the task keeps
its time locally. If both apps move the same event independently, Today MD
keeps the local time separately and leaves the Calendar event intact.

**Link Swift App Blocks…** connects upcoming events that the Swift app created
to the same tasks here. It works for tasks you brought over with an import or
folder sync, and the Swift app still recognizes the events.

**Disconnect** pauses Calendar updates and resets the default for new
blocks to local storage. Edits to previously linked blocks, including
removals, sync when you reconnect. **Refresh** checks for changes on demand.

## Edit a task beside the board

Click a card or list row to open its details. Click another task to switch.
Today MD saves existing tasks when you pause typing and before you switch
tasks, close the editor, or quit. Press **Command-S** to save immediately.

- Drag the divider to resize the panel. Double-click it to reset the width to
  380 points. Today MD remembers the width when you reopen the app.
- If space runs short, the left sidebar collapses first. In a narrow window
  the editor opens as a sheet. Your sidebar preference stays unchanged.
- Click **Expand note** for a larger editor. Press **Escape** to return to
  the panel and **Escape** again to close it.
- Type in **Add a step** and press **Return**. Click **Markdown** to edit the
  full note, including the checklist. Click **Notes** to switch back.
- Click the minus button beside a step to remove its line from the note.
- Click **Checklist** to collapse or expand the steps. Open steps appear
  first in this section. The Markdown keeps its original order.
- Click a checkbox in Notes or its marker in Markdown to toggle that step.
  Examples inside fenced code blocks stay plain text.

Both views edit the same Markdown. The notes view shows a trailing checklist
below the text. Checkboxes between paragraphs also stay in the text so you
can edit the surrounding paragraphs without moving those checkboxes.

### Format a note

Use the **Aa** menu in Notes or the toolbar in Markdown. Notes shows
headings, emphasis, links, and code in place. Click a line to reveal its
formatting marks. **Insert Link** in the menu turns selected text into a link.
When the cursor is inside a note, formatting shortcuts
take priority over board commands.

| Action | Keys |
| --- | --- |
| Heading levels 1, 2, and 3 | ⌘1, ⌘2, ⌘3 |
| Bold, italic, and strikethrough | ⌘B, ⌘I, ⇧⌘S |
| Inline code and code block | ⌘K, Command plus backtick |
| Bullet list, numbered list, and checklist | ⇧⌘L, ⇧⌘O, ⇧⌘T |
| Divider | ⇧⌘D |
| Indent or outdent list items | Tab, Shift-Tab |

Press **Return** to continue a list. A new checkbox starts unchecked. Press
**Return** again on the empty item to leave the list. Indentation stops at
three levels.

## Edit tasks in Obsidian

Today MD creates one Markdown file per task, including completed tasks.
You can edit these files in any text editor. To jump between Today MD and
Obsidian, set up the folder once.

1. In Today MD, choose **File > Open Markdown Archive**.
2. In Obsidian, choose [Open folder as vault](https://obsidian.md/help/vault)
   and select that **Markdown Archive** folder.
3. Right-click a card and choose **Open in Obsidian**, or open its details
   and press **⇧⌘M**. **Show Markdown File in Finder** locates just that note.

Edit the body or check off steps in either app. To change the task itself,
edit the [properties](https://obsidian.md/help/properties) at the top of
the note. Leave `today_md_id` and `today_md_format` in place.

| Property | What it changes |
| --- | --- |
| `title` | Card title. Changing it keeps the filename stable for links. |
| `list` | List name. Use `Inbox` for no list. A new name creates a list. |
| `lane` | `Today`, `This Week`, or `Backlog` |
| `starred` | `true` or `false` |
| `done` | `true` completes the task. `false` reopens it. |
| `today_md_start` | Local start time, such as `2026-12-30T09:15` |
| `today_md_minutes` | Block length in minutes. Allow at least 15 minutes and finish by midnight. |
| `workspace_group` | `later` in the Today lane or `inbox` in Backlog |
| `estimate_minutes` | Time estimate from 1 to 1440 minutes |
| `completed_at` | Completion time, such as `2026-12-27T05:40:00Z` |

Remove both scheduling properties to clear a time block. A new schedule in
Markdown starts as a local block. Editing an existing linked block updates
the chosen calendar. Calendar identifiers stay out of Markdown.

Today MD watches the folder and checks it again when you return to the app.
It preserves extra properties such as aliases and tags. A task edit updates
only that note. Renaming a list updates the notes in that list. Reordering
cards within a lane leaves the files alone.

- **Create a task** by saving a nonempty UTF-8 `.md` file at the top level
  of the archive. Today MD uses its `title`, first-line `#` heading, or
  filename, in that order. It adds task properties to the file once.
  Hidden files, symlinks, and subfolders are skipped.
- **Rename a file** in the archive to change its name in Obsidian. Its ID
  keeps the same task linked in Today MD.
- **Delete a task** in Today MD. Its file moves into **Deleted Notes** beside
  the archive. Removing only the file leaves the task in place, so Today MD
  recreates the file at the next refresh.
- **Resolve simultaneous edits** with **Keep both** to save your draft as
  a separate task, or **Discard…** to keep the version on disk. If the app
  was interrupted and both saved versions changed, it keeps the local one
  as a separate task on restart. Importing a change to the board clears the
  app's undo and redo history.
- **Refresh manually** with **⇧⌘R**. If the archive pauses, check for invalid
  properties or duplicate task IDs, correct the affected files, and refresh.

## Bring in notes and backups

- **File > New Task from Markdown…** opens a UTF-8 `.md` file as a draft.
  Review the title, lane, and list before saving. The original file stays
  untouched. A note from the Swift Markdown archive can reuse an existing
  list with the same name.
- Right-click a task and choose **Export Note…** to save a single Markdown
  document, or **Copy Markdown** to paste it elsewhere. **File > Export Markdown…** writes a checklist of the entire
  board grouped by lane.
- **File > Export Backup…** creates a dated folder with a JSON backup and one
  Markdown file per task. The Swift app can import the JSON file too, but
  ignores stars and time blocks.
- **File > Import from Swift App…**, also in Settings, reads the Swift app's
  database directly.
  It never changes that database, so you can keep both apps installed.
- **File > Import Backup…** accepts backups from both apps. Choose **Merge** to add the backup's tasks to
  this board or **Replace** to swap the whole board. The app shows the
  counts first and keeps the previous workspace in `before-restore.json`
  until the next import. You can also undo the import during the session.

A merge never changes or removes a task that is already on the board. Lists
with the same name are combined. Merge compares the title, list, lane,
completion, note, Workspace group, estimate and completion time. It keeps
both copies when those fields differ, so you can recover a different
estimate from a conflict backup. Merging the same backup twice adds
nothing the second time. Merged time blocks start as local blocks.

Swift imports assign new local IDs. **Replace** also remembers the Swift
IDs, so importing an updated Swift backup keeps the filenames of matching tasks. Native
subtasks become Markdown checkboxes. When a matching checkbox already
exists, its state takes precedence. Creation dates, estimates, completion
times and follow-up links carry over. Sync history stays in the backup.

## Sync a folder between Macs

Choose **File > Folder Sync…** and select a folder in iCloud Drive, OneDrive
or another synced location. Do the same on your other Macs. The Swift app
can use the same folder, so you can run either edition on each Mac.

Today MD syncs two seconds after a change, when a file in the folder
changes, when you return to the app, and before it quits. It waits while you
have an unfinished edit. A Mac that only has the sample tasks adopts the
tasks already in the folder.

| In the sync folder | Contents |
| --- | --- |
| `today-md-sync.json` | Lists and tasks, with a version counter per Mac |
| `Markdown Archive/` | One note per task in the Swift app's format. You can edit these files or add new ones. |
| `Conflict Backups/` | The version you didn't choose, and edited notes that were replaced |

If this Mac and the folder both changed since the last sync, Today MD stops
and shows a warning in the toolbar. Open it and choose **Use Folder Version**
or **Keep This Mac's Version**. The other version is saved in `Conflict
Backups` first. To bring its tasks back, merge it with **Import Backup…**.

- Sync saves edits from shared Markdown files to `today-md-sync.json`.
  Removing the last `estimate_minutes` property from a tracked note clears
  its estimate. An invalid estimate pauses sync until you correct the file.
- If a Markdown export fails after the JSON saves, fix the folder and choose
  **File > Sync Now**. The app resumes the export even after a restart.
- Stars and time blocks sync between Blood apps. The Swift app doesn't have
  them and drops them from the file when it saves. Each Mac that already
  has the task keeps its own values.
- Estimates, Later, Inbox, completion times and follow-up links use the format
  of the Swift Workspace branch. Released Swift versions drop them on save.
  This app then keeps its own values.
- Calendar connections stay on each Mac. A synced time block moves the
  linked event only on the Mac that created it.
- Receiving changes clears undo and redo, as with edits from Obsidian.
- **Stop Syncing…** leaves your tasks and the folder's files in place.
- The local **Markdown Archive** uses a different format. Choose a folder
  outside Today MD's own data folder for syncing.

## Files on this Mac

The app stores `workspace.json`, `preferences.json`, `Markdown Archive/`,
`markdown-index.json`, `folder-sync.json`, Calendar settings, linked block records and recovery files in
`~/Library/Application Support/Today MD Blood/`. Choose **Settings > Show
Data in Finder** to locate the workspace. The app holds an exclusive lock
and replaces the JSON file atomically on save. If an external edit changes
the file, it stops saving until you reopen the app. Undo and redo keep up
to 100 snapshots per direction, limited to 64 MiB per stack.

Set `TODAY_MD_HOME` to use another directory for testing. The app never
changes the Swift database, and reads it only when you import from it. It reads a
sync folder only after you choose one. This edition has no purchases.

## Development and verification

[main.blood](src/main.blood) owns the event loop. [board.blood](src/board.blood)
and [selection.blood](src/selection.blood) define individual and batch edits.
[store.blood](src/store.blood) handles persistence, recovery, and undo.
[archive.blood](src/archive.blood) selects changed notes,
[archive_note.blood](src/archive_note.blood) reads and writes properties,
and [reconcile.blood](src/reconcile.blood) imports external edits.
[folder_sync.blood](src/folder_sync.blood) exchanges boards with a shared folder,
[shared_archive.blood](src/shared_archive.blood) reads and writes the Swift
snapshot, and [shared_note.blood](src/shared_note.blood) reproduces the note
fingerprints from
[TodayMdObsidianBridge.swift](../macos/today-md/Helpers/TodayMdObsidianBridge.swift).
Change both when the shared format changes.
[backup.blood](src/backup.blood) restores and merges backups,
[export.blood](src/export.blood) writes them, and [swift.m](native/swift.m) reads
the Swift database.
[plan.blood](src/plan.blood) defines groups, quick capture and the work log.
[workspace.blood](src/workspace.blood) handles Workspace commands and
[workspace_view.blood](src/workspace_view.blood) draws it.
[schedule.blood](src/schedule.blood) calculates times and availability.
[planner_view.blood](src/planner_view.blood) lays out both calendars,
[week.m](native/week.m) handles grid gestures, and
[calendar_sync.blood](src/calendar_sync.blood) reconciles linked blocks
through the [EventKit bridge](native/calendar.m).
[capture.blood](src/capture.blood) handles quick drafts and menu bar commands.
[capture_view.blood](src/capture_view.blood) draws both panels and
[capture.m](native/capture.m) manages the system shortcut, panels and status item.
[editor.blood](src/editor.blood) manages drafts and
autosave. [details.blood](src/details.blood) draws the same editor in the
panel and the sheet. [formatting.blood](src/formatting.blood) edits the
source, while [note_styles.blood](src/note_styles.blood) supplies the display
styles. [search.blood](src/search.blood) ranks tasks and builds previews.
[appkit.blood](src/appkit.blood) declares the bindings to
[AppKit](native/appkit.m) for windows, glass, text controls, and drag sessions.

```sh
pnpm test:blood
bash apps/blood/scripts/blood.sh check
bash apps/blood/scripts/blood.sh lint
bash apps/blood/scripts/blood.sh test --release --guard
```

The standard tests run without opening windows. The layout tests measure
detached AppKit views, including a board with 1,000 extra tasks.
[guest-ui.swift](tests/guest-ui.swift) is a separate interactive check.
It uses Accessibility and input events to select, drag, format, and delete
sample tasks in temporary workspaces. It also checks live Markdown edits,
conflicts, inline creation, menu bar actions, the global shortcut, calendar
dragging and resizing, and file identities across relaunches. The system-wide
input checks run inside a Tart guest with its shared inbox mounted.
Run it only in an isolated macOS desktop session with the built app at
`dist/Today MD.app`. From this folder, run
`swift tests/guest-ui.swift --isolated-desktop` in that session.

Each part can also run on its own, so two guests can share the work. Append
the app's path and one of `--board-only`, `--capture-only`, `--archive-only`,
`--planner-only`, `--main-only`, `--workspace-only`, `--pages-only`,
`--sync-only` or `--import-only`. The last four cover Workspace, folder sync
between two running copies, and imports and exports. They only run when named.

The optional EventKit check uses a [separate test helper](tests/calendar-fixture.swift)
in a disposable Tart guest. The helper creates a uniquely named local calendar,
reads back the changes made through Today MD, simulates a move by another
calendar client, and removes only its own test calendar. The helper is
excluded from the distributed app.

To build that helper without launching it, run
`bash scripts/build-calendar-fixture.sh` from this folder. Stage the resulting
bundle under `~/Applications/CodexTests/PlannerFixture.<run>/` in the test
guest. Set `TODAY_MD_FIXTURE_APP` to its guest path and
`TODAY_MD_TEST_CAPTURE_DIR` to a fresh directory under
`/Volumes/My Shared Files/results/calendar-<run>/`. In that expendable guest
only, add `--events-only` to the interactive test command to exercise the
real Calendar connection, or `--swiftcal-only` to link a block created by the
Swift app. The test can approve Calendar access for the
two guest test apps. Never run this check in a personal desktop session.

## Release the app

Releases use the certificates, secrets and Sparkle key described in the
[Swift release guide](../macos/RELEASE.md#one-time-setup). Allow tags matching
`blood-v*` in the **macos-release** environment first.

1. Raise the version in [package.blood](package.blood), and the version and build
   number in [Info.plist](assets/Info.plist).
2. Merge the change, then push a tag such as `blood-v0.2.0`. The
   [workflow](../../.github/workflows/release-blood.yml) tests, signs, notarizes
   and publishes a universal app.

The app updates from its own signed feed in the `blood-feed` release. Blood
releases are never marked as latest, because installed Swift apps update from
GitHub's latest release. Keep the `blood-feed` release in place.

If the app is public but the feed update failed, rerun the release workflow
for the same tag. It verifies the published files and resumes the feed update
without rebuilding the app. It stops for an unfinished draft or a newer feed.

To check packaging without credentials, run
`TODAY_MD_REHEARSE=1 bash apps/blood/scripts/release.sh`.
