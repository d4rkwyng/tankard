# Running brew

[Back to architecture](../architecture.md).

## The queue and processes

- `CommandQueue.enqueue` is synchronous, so commands run in the order they were called. One worker
  runs each to the end.
- Each upgrade is its own `brew upgrade --formula|--cask <tap>/<name>`: full names, because a
  formula and a cask can share one. `HOMEBREW_NO_AUTO_UPDATE=1` keeps the versions the list showed.
- brew has no terminal, so sudo can't read a password from it. See
  [the password dialog](password-dialog.md).
- Cancelling sends SIGINT to brew's whole process group, so brew can undo its unfinished step, then
  SIGTERM after 15 s and SIGKILL after 15 s more.
- Pins, services and other quick commands stop after 60 s.

## Downloads

- Before a run, `Prefetch` queues one `brew fetch` per kind, even for one package: a download can
  be stopped safely, an install can't. Left out: packages that compile, pinned formulae and
  `version :latest` casks.
- A failed fetch fails nothing. The package's own step downloads again.
- brew prints no progress without a terminal, so Tankard watches the downloads folder. The total
  comes from the bottle's manifest or one HEAD request, tried again after 2, 5 and 15 s.
- An unfinished download is `<sha256 of the URL>--<name>.incomplete`. Since brew 7.0.23 a cask's has
  no name: `<sha256>.incomplete`. Tankard reads both.

## Stop Now

`StopSafety` decides. `brew update` and `brew fetch` stop at once. An install, upgrade, reinstall
or uninstall stops only at a safe point: at the password dialog, or during a build from source.
Otherwise brew finishes the package and nothing starts after it.

## Waiting for Homebrew's lock

When a step fails on brew's lock, `BrewLockWait` finds the lock file from brew's message and checks
every 2 s with `lsof` whether someone still holds it. Tankard never takes the lock. It gives up
after 15 minutes or 30 failures. Autoremove and Replace don't wait: what they would do can change.

## Quitting

brew writes into Tankard's pipe, so if Tankard just quit, brew's next write would fail and it would
roll back. `QuitGuard` therefore asks first. **Quit Anyway** appears only while Stop Now is
holding; it leaves the install running, and the next launch checks how it ended.

`RunJournal` records a run's packages. If a quit or crash leaves one behind, the next launch offers
the rest, through the normal plan.

**One Tankard at a time** (`SingleInstance`). A second launch of the same build brings the first
forward. A copy older than the app on disk is asked to quit, never forced.

**Relaunching** uses a detached shell helper that waits for this process to exit. It opens the app
only if it's signed by the same team.

## Status and the cache

The window opens from `status.json`, then reads brew again if that is over an hour old or brew's
folders changed. A failed read keeps the data on screen. Reading never runs `brew update`.

## Scheduled work

`BackgroundChecker` is the one timer. Nothing starts while the Mac sleeps or is offline, or for 30 s
after either ends.

**Background `brew update`** runs once per check interval. An update in Terminal counts. It stops
after 15 minutes or when the Mac sleeps. Failures are one quiet History line.

**Notifications** compare with a saved baseline. The first check only records. A failed check
changes nothing. Something the user saw in the window isn't announced again.

**Automatic updates** add these conditions: AC power, 10 minutes idle, and 5 minutes since launch.

- Bottles only. A formula is skipped if it, an outdated dependency or an installed dependent would
  compile, or is held by a pin, skip, wait or version rule.
- brew's installed-dependents check is never turned off: that could leave a package linked to a
  library that's gone. If brew.env turns it off, automatic updates pause.
- Every command gets `HOMEBREW_NO_SUDO=1`. Casks also get `HOMEBREW_NO_UPGRADE_QUIT_CASKS=1`. A cask
  is skipped while its app is open, unless the user [leaves it open](remote-safe-upgrades.md#what-to-do-with-an-open-app).
- A step or download that hangs stops after an hour.

To try one safely: `defaults write net.mindtricks.tankard autoUpdateDryRun -bool true` plans and
logs without running brew. `autoUpdateOnly -array xz` limits it to named packages.

## Uninstall and rollback of formulae

- Uninstall runs with `HOMEBREW_NO_AUTOREMOVE=1` and removes only the dependencies the user saw,
  checking each again first.
- `brew uninstall --dry-run` (brew 7.0.13) runs before it with the same environment. Anything extra
  needs a second yes. If the preview can't be read, nothing runs.
- brew refuses the whole list when something installed needs one of the packages. That package stays,
  and Tankard asks again about the rest.
- A second uninstall during the preview is refused with a notice, not queued.
- brew removes one version at a time and exits 0, so several versions take several steps. `--force`
  isn't used: it skips the pin check and the lock. The preview does use `--force` then: without it,
  brew leaves out the dependencies only the newest version needs, and removes them all the same.
- A rollback lists the versions on disk and reads the `opt` link right before removing one. It
  never removes the version it's restoring, or the last one left.
- If a rollback stops between uninstall and link, the next launch gives the `brew link` command.

**Clean Up** runs with `HOMEBREW_NO_AUTOREMOVE=1` too: `brew cleanup` would otherwise uninstall
packages its preview doesn't list.
