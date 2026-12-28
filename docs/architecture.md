# Tankard architecture

For people changing Tankard's code. To use the app, read [Tankard Help](usage.md).

Tankard is a SwiftUI app that reads brew's JSON and runs brew commands one at a time. It has no
third-party libraries, no Xcode project, no helper daemon and no App Sandbox (brew can't run in
one). It needs macOS 14.

## Where to look

| Topic | Page |
|---|---|
| **Environment and Intelbrew detection:** what brew gets, brew.env, proxies, credential masking | [internals/environment.md](internals/environment.md) |
| **Running brew:** the queue, downloads, Stop, quitting, automatic updates, notifications | [internals/running-brew.md](internals/running-brew.md) |
| **Sudo password dialog** | [internals/password-dialog.md](internals/password-dialog.md) |
| **Remote-safe upgrades** and restarting open apps | [internals/remote-safe-upgrades.md](internals/remote-safe-upgrades.md) |
| **Changing apps:** Adopt, Replace, Put Back, uninstall and zap, App Management | [internals/apps.md](internals/apps.md) |
| **Other features:** package status, version comparison, Discover, What's Changed, waiting, Storage, Brewfile reads, services | [internals/features.md](internals/features.md) |
| **JSON output** and the `tankard` command-line tool | [internals/cli-and-json.md](internals/cli-and-json.md) |
| **Demo mode, screenshots and tests** | [internals/demo-and-tests.md](internals/demo-and-tests.md) |
| **Signing a release**, release checks and release notes | [internals/releasing.md](internals/releasing.md) |

These pages say what the code can't: the rules, and why. The long version, with the history of
each decision, is this file [as of 0.9.19](https://github.com/d4rkwyng/tankard/blob/v0.9.19/docs/architecture.md).

## Building

You need the Command Line Tools with Swift 6.0 or later. Xcode isn't required.

```sh
Scripts/test.sh                    # unit tests
Scripts/bundle-app.sh              # dist/Tankard.app for this Mac, ad-hoc signed
Scripts/bundle-app.sh --universal  # Intel and Apple silicon
swift build -c release             # the CLI: .build/release/tankard
```

- Use `Scripts/test.sh`, not plain `swift test`, unless you have Xcode: it adds the paths Swift
  Testing needs with the Command Line Tools.
- **Strings** live in `Resources/Localizable.xcstrings`. `Scripts/l10n.py compile` writes the
  `.strings` files.
- **The version** is `TankardVersion.source` in `Sources/TankardCore/Version.swift`. A release
  fails if the app, the tag and that file disagree.
- **The icon** is `Resources/AppIcon.icns`; `Scripts/make-icon.sh` rebuilds it.
- **A build from a zip is quarantined** unless it's notarized. Clear it with
  `xattr -dr com.apple.quarantine Tankard.app`.

## Code

| Target | What it holds |
|---|---|
| `TankardCore` | Reading brew: JSON, versions, status, Intelbrew detection, environment rules, process runners. No UI, no app state. |
| `TankardAppModel` | Everything the app does, without SwiftUI, so it can be tested. |
| `TankardApp` | SwiftUI views, menu-bar icon, Settings, themes. |
| `AskpassSupport`, `tankard-askpass` | The sudo password dialog, a separate signed helper. |
| `tankard` | The command-line tool. Not part of the app. |

Start with these in `TankardAppModel`:

| File | Role |
|---|---|
| `AppStore.swift` and `AppStore+*.swift` | The app's state (`@Observable`, main actor) and the flow of each feature |
| `CommandQueue.swift` | Runs every command that changes something, strictly in order |
| `UpgradeSession.swift` | One run: per-package state, log, stop controls |
| `AutoUpdate.swift` | Automatic updates: when they're due, what's skipped, the run |
| `Demo*.swift` | Fake brew for demo mode |

Files in `~/Library/Application Support/net.mindtricks.tankard`: history, auto-update log,
restore points, first-seen versions, storage history, kept app copies and safety copies. Caches
are in `~/Library/Caches/net.mindtricks.tankard`.

## Rules that keep it safe

1. **No shell.** Arguments go straight to `posix_spawn`, with an environment built from scratch.
2. **One change at a time.** Every command that changes something goes through `CommandQueue`.
   Reads run beside it. An actor isn't enough: actors are re-entrant at each `await`, so a second
   brew could start.
3. **Read back, don't assume.** After a run, Tankard reads brew's status again. brew can exit 0
   without doing the work.
4. **Check again right before acting.** Uninstall, autoremove, rollback, remote sessions and
   brew.env are read again just before the step, because the queue may have waited.
5. **If a preview can't be read, don't run.**
6. **Never delete the only copy of an app.** Copy, verify, swap, verify, and only then delete.
7. **Mask credentials** wherever text is written, never in what brew gets.
8. **Tests never reach this Mac.** Dependencies that touch it are nil or fake in tests and demo.

## Rules for the UI

- **`App.body` is pure.** It reads no changing `@Observable` state and writes none. 0.3.0 crashed
  at launch in release builds because it did.
- **Use `State(initialValue:)`, not `@State`.** In the macOS 27 SDK, `@State` is a macro whose
  plugin comes only with Xcode.
- **Themes are values, not view branches.** An `if` per theme gives each its own view identity,
  so switching rebuilds the table and loses the scroll position. A theme may change colors, never
  a size or a control. `Scripts/layout-check.sh` and `Scripts/theme-geometry-check.sh` check this.
- **A new main-window sheet** goes in both `isSheetPresented` and `dismissPresentations`.
