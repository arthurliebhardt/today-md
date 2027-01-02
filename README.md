# today-md

Monorepo for the native today-md macOS apps (the shipped Swift edition and the
new [Blood](https://blood-lang.org/) edition) and the public landing page.

| Package | Path | Stack |
|---|---|---|
| `@today-md/macos` | [`apps/macos`](apps/macos/README.md) | Swift 6, SwiftUI, SQLite |
| `@today-md/blood` | [`apps/blood`](apps/blood/README.md) | Blood with an AppKit bridge |
| `@today-md/landingpage` | `apps/landingpage` | React 18, Vite 5, Tailwind CSS |

## Commands

Run these from the monorepo root after `pnpm install --frozen-lockfile`:

```sh
pnpm dev:landingpage    # Vite at http://localhost:8080
pnpm dev:macos          # Build and open the Swift macOS app
pnpm dev:blood          # Build and open the Blood macOS app
pnpm build:macos        # Build the Swift app
pnpm build:blood        # Build Today MD.app and Today-MD-Blood.zip in apps/blood/dist/
pnpm test:blood         # Run Blood tests and offscreen AppKit checks
pnpm build              # Build all packages through Turborepo
pnpm test               # Run all three packages' test suites
pnpm lint               # Lint the Blood app and landing page
pnpm type-check         # Type-check all three packages
```

Building the Blood edition requires an Apple silicon Mac with the macOS 26 SDK
or newer; the resulting universal app runs on Apple silicon and Intel Macs with
macOS 14.4 or newer. The first Blood build uses Blood 0.0.25 or downloads and
verifies the pinned compiler into `.build/toolchains`.

App-specific commands can also be run with a workspace filter, for example:

```sh
pnpm --filter @today-md/landingpage test:watch
pnpm --filter @today-md/macos test
pnpm --filter @today-md/blood test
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

Detailed development and release instructions live in
[`apps/macos/README.md`](apps/macos/README.md) (Swift) and
[`apps/blood/README.md`](apps/blood/README.md) (Blood).
