# Today MD

Today MD is a local task planner for macOS. The default development app is a
new [Blood](https://blood-lang.org/) implementation with native Liquid Glass
controls. The existing Swift edition still builds and ships independently.

![Today MD board in light mode](apps/blood/docs/board.png)

[Dark mode](apps/blood/docs/board-dark.png) · [Markdown editor](apps/blood/docs/task.png) · [Calendar planner](apps/blood/docs/calendar-planner.png) · [Week view](apps/blood/docs/upcoming-week.png)

| Package | Path | Purpose |
|---|---|---|
| `@today-md/blood` | [apps/blood](apps/blood/README.md) | Blood planner with an AppKit bridge |
| `@today-md/macos` | [apps/macos](apps/macos/README.md) | SwiftUI and SQLite release targets |
| `@today-md/landingpage` | `apps/landingpage` | Public site built with React and Vite |

## Run the Blood app

The app runs on Apple silicon and Intel Macs with macOS 14.4 or newer. Building
it needs an Apple silicon Mac and the macOS 26 SDK or newer.
From the repository root, run `pnpm dev:macos` to build and open the app.
To build without opening a window, run `pnpm build:macos`.
The build writes `Today MD.app` and `Today-MD-Blood.zip` to `apps/blood/dist/`.

The first build uses Blood 0.0.25 or downloads the pinned compiler into
`.build/toolchains` and verifies its SHA-256 checksum. No global installation
or JavaScript dependencies are required for the native app.

The Blood app has its own data folder. To bring over existing tasks, choose
**File > Import from Swift App…**. See the [app guide](apps/blood/README.md) for what carries over.

Today MD keeps a Markdown file for each task. Choose **File > Open Markdown
Archive** to [edit those files in Obsidian](apps/blood/README.md#edit-tasks-in-obsidian).

Press **⌘4** for [Workspace](apps/blood/README.md#plan-and-document-work-in-workspace),
a daily list beside a page for each task.
Press **⌘3** to [plan your week](apps/blood/README.md#plan-a-week), or
**⇧⌘W** to show the next seven days beside the board. Time blocks stay
local until you connect macOS Calendar and choose a destination calendar.

## Workspace commands

Run `pnpm install --frozen-lockfile` before using the workspace commands.

```sh
pnpm dev:landingpage    # Vite at http://localhost:8080
pnpm dev:swift          # Open the Swift edition
pnpm build              # Build both desktop editions and the site
pnpm test:macos         # Run Blood tests and offscreen AppKit checks
pnpm test               # Run all three packages' test suites
pnpm lint               # Check the Blood app and site
pnpm type-check         # Check all three packages
```

## Deployment

The landing page Docker image must be built with the monorepo root as its context:

```sh
docker build -f apps/landingpage/Dockerfile .
```

The deployment workflow is path-filtered to the landing page and shared workspace
files. Before enabling it in a new GitHub repository, migrate the existing
`KUBECONFIG_BASE64` and `DISCORD_WEBHOOK` secrets and grant the repository access
to `ghcr.io/liebhardt-io/today-md-landingpage`.

The Swift edition's development and release instructions remain in
[`apps/macos/README.md`](apps/macos/README.md).
