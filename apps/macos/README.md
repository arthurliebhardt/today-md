# today-md

Native macOS task manager for planning work across `Today`, `This Week`, and `Backlog`.

Built with SwiftUI, `@Observable` models, and a local SQLite store, `today-md` keeps tasks, subtasks, and Markdown notes in a lightweight local-first desktop app.

The Mac App Store edition is a free download limited to **one list and five total tasks**. A **$19.99 one-time today-md Pro unlock** removes those limits and enables Calendar Planner, Week View, folder sync, and external Markdown reconciliation. Source builds and GitHub releases continue to include the complete feature set under the MIT license.

![today-md screenshot](docs/image.png)

## Features

- Multiple task lists with custom names, icons, and colors
- Kanban-style planning lanes for `Today`, `This Week`, and `Backlog`
- Task detail view with subtasks and Markdown notes
- Drag-and-drop task movement and reordering
- Global search across task titles, notes, and subtasks from the centered toolbar search field
- Import and export of task data as JSON backups, with markdown note exports alongside them
- Automatic mirror of every task as a `.md` file in Application Support
- Obsidian-compatible markdown round-tripping for editing existing tasks and creating new ones from the markdown archive or sync folder
- Seeded sample data on first install

## Tech Stack

- Swift 6
- SwiftUI
- Observation (`@Observable`)
- SQLite with FTS-backed search
- AppKit integrations for file import/export panels

## Requirements

- macOS 14.0+
- Swift 6.2+

## Getting Started

Build from the command line:

```bash
swift build
swift run today-md
```

For a real macOS app launch with the proper app icon, build and open the `.app` bundle instead:

```bash
bash scripts/dev-run.sh
```

Or open `today-md.xcodeproj` in Xcode and run the `today-md` target.

The app stores its local data in SQLite. In development builds that is `~/Library/Application Support/today-md/today-md.sqlite`; the sandboxed app bundle stores the same data inside its macOS container. Packaged app builds seed sample data on first launch. `swift run` now launches against a dedicated showcase database in `.build` and resets it to the example dataset on every local start.

## Project Structure

- `Package.swift`: Swift Package manifest for `swift build` / `swift run`
- `today-md/TodayMdApp.swift`: app entry point and SQLite-backed observable store
- `today-md/ContentView.swift`: split-view shell, search, settings, import, and export flows
- `today-md/Models`: observable models plus codable archive types
- `today-md/Helpers/TodayMdDatabase.swift`: SQLite schema, load/save, and full-text search
- `today-md/Helpers/TodayMdTransferService.swift`: JSON backup import/export and markdown archive mirroring
- `today-md/Views`: board, sidebar, and task detail UI

## Installation

Download the latest `.zip` from the [Releases](https://github.com/arthurliebhardt/today-md/releases) page.

1. Unzip `today-md-v1.8.0-macos.zip`
2. Move `today-md.app` to your Applications folder
3. On first launch macOS will block the app because it's not notarized:

   <img src="docs/gatekeeper-blocked.png" width="280" alt="macOS Gatekeeper blocked dialog" />

4. Open **System Settings → Privacy & Security** and click **Open Anyway**:

   <img src="docs/gatekeeper-open-anyway.png" width="600" alt="macOS Privacy & Security — Open Anyway" />

Alternatively, remove the quarantine flag via Terminal before opening:

```bash
xattr -d com.apple.quarantine /Applications/today-md.app
```

## Data Portability

Each export creates a dated `today-md-eport-{date}` folder containing the JSON backup and a markdown notes folder. Imported data can either be merged into the existing SQLite store or replace it completely.

Every task is mirrored automatically as a Markdown file in `~/Library/Application Support/today-md/Markdown Archive/`. Editing those files updates the app on the next archive reconciliation pass, and new `.md` files created there or inside a sync folder can be imported as tasks.

New Markdown files without task IDs receive stable identities based on their filenames; the next archive export embeds those IDs in the files. Applying changes from folder sync or external Markdown clears earlier task undo/redo history so an undo cannot overwrite the imported changes. Subsequent local edits can still be undone.

Folder sync records deleted task IDs in its JSON snapshot and embeds a content fingerprint in exported Markdown. This prevents delayed files from restoring deleted tasks and detects external edits independently of file timestamps. Changes to the same task in both JSON and Markdown require conflict resolution; ambiguous edits from older exports are also preserved for review. Conflict resolution backs up the current local data and any conflicting cloud snapshot before publishing the chosen version. Use an updated app on every syncing Mac to retain this metadata.

Search is powered by a local SQLite full-text index over task titles, markdown notes, and subtask text.

## Contributing

Contributions are welcome. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for setup, workflow, and pull request guidelines.

## License

Released under the MIT License. See [`LICENSE`](LICENSE).
