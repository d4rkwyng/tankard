# Other features

[Back to architecture](../architecture.md).

## Package status

Each package has one status. The first that fits wins:

| Status | Meaning |
|---|---|
| `newer` | Installed version is newer than the tap's, and brew doesn't call it outdated |
| `noBottle` | The current version has no bottle this Mac can use |
| `source` | Installed without a bottle, or from HEAD |
| `bottle` | Poured from a bottle |
| `cask` | A cask. It can also be `newer`. |

**Never say "Built from source".** brew's receipt looks the same for a compiled formula and one that
downloads a ready-made program.

**A bottle fits** if it's for this macOS, `all`, or an older macOS on the same CPU, and its Cellar
setting allows this prefix. The older-macOS rule is how Sequoia uses Intelbrew's Sonoma bottles.

**An upgrade is available** when brew says so. One exception: brew can leave out a self-updating
cask, and Tankard adds it only if both brew's record and the app itself are clearly older.

**Replace with Bottle** leaves out pkgconf when its bottle is for another macOS: Homebrew rebuilds
it after upgrades, so the swap would loop.

## Version comparison

`BrewVersion` and `PkgVersion` are ports of brew's `version.rb` and `pkg_version.rb`.

- Known gap: brew's `version_scheme` isn't in `brew info`, so a version under an old scheme could
  show as `newer`. In practice brew already marks it outdated.
- Cask `latest` is never compared.
- Don't call `brew ruby` to compare. It's a developer command and moves `brew update` to the default
  branch; Intelbrew depends on release tags.

## Discover

| | Standard Homebrew | Intelbrew mode |
|---|---|---|
| Catalog | formulae.brew.sh, kept an hour with its ETag | The local taps, read as text; no Ruby runs |
| Details | From the catalog | `brew info` for the rows on screen |
| Install counts | Kept a day | None |

Nothing is fetched until Discover or Adopt Apps opens. If a download can't be read, the saved copy
stays.

**Intelbrew build times** come from a file on intelbrew-core's releases, only when a compile warning
shows. No data means no estimate, never zero.

## What's Changed

- The project comes from the download URL. Only plain `https://github.com` addresses count, because
  a tap's author writes that URL.
- A click makes one or two requests to `api.github.com`, without cookies or sign-in.
- Notes are shown only when a release's tag clearly names the version. Other releases must use the
  same tag style.
- Notes are untrusted: they're cut to 60,000 characters, stripped, and drawn as plain text. Links are
  built from the owner, name and tag, not taken from the answer.

## Wait before upgrading

- Every successful read records when each offered version was first seen, even with the setting off.
- `waitingUntil` is set only on what nothing else holds. Everything built on `isUpgradeTarget` then
  leaves it out.
- A formula with a known vulnerability, and a `latest` cask, never wait.
- A clock change or damaged file can't hold a version longer than its days.

## Storage

Sizes of packages come from `brew info --sizes`; `FolderSize` measures the rest the way brew does.
Old versions are taken out of their package's size, so nothing counts twice. What can't be read makes
a size "At least", never zero. Removing a kept copy renames it first, so a cut-off delete can be
finished later.

## Vulnerability scan

`brew vulns --json`, standard output only. A finding applies only while the installed version is the
one brew checked. A failed or timed-out scan (60 s) keeps the last result.

## Brewfile reads

A Brewfile is Ruby, and `brew bundle` runs it. So:

1. Tankard reads the file once, only if it's a regular file of at most 1 MB, not a link.
2. It previews the text without running it.
3. After the user agrees, brew gets a private copy of the same bytes. If the file changed since the
   preview, nothing runs.

Files the Brewfile loads by a relative path aren't found from that copy, so Tankard warns about them.
Export writes a temporary file, backs up the old Brewfile, then swaps with one rename.

## Services

`brew services stop` can fail with only a warning and exit 0. Tankard treats that as a failure.
Services that run as root get no buttons, only the `sudo` command.

`brew services restart` stops the service before it looks for its file. So if a service runs from a
file of the user's that is gone, Tankard doesn't restart it. brew's own temporary files don't count.

## Accounts

`AccountRunabilityProbe` checks the `admin` group and whether brew's folders are writable.

| Result | Allowed |
|---|---|
| `full` | Everything |
| `limitedNoSudo` | Formulae, not steps that need a password |
| `readOnly`, `blocked` | Looking only; no `brew update` |

An administrator gets `readOnly` when the Homebrew checkout belongs to another account and neither it
nor `var/homebrew/locks` is writable: brew refuses every change then.

`LockedHomebrew` finds a Homebrew this account can't open. The welcome screen then offers no
installer, because Homebrew's `install.sh` would `chown` the folders to this account.

## First run

The welcome screen looks for brew every 3 seconds. `bin/brew` appears before the installer is done, so
Tankard runs no brew until Homebrew's own Ruby is there: a brew command could take the Ruby download's
lock and make the installer fail. It then waits until no brew runs, and until the script it opened in
Terminal has ended (the script writes its process id next to itself): Intelbrew's installer still adds
its tap for minutes. When the command was pasted into Terminal, no brew may run for 10 seconds first: about
2 seconds pass between that installer's brew commands. If brew has no Ruby and no brew runs for 20 seconds, the installer has stopped and Tankard
asks brew anyway.

## Revert and Uninstall Homebrew

Tankard writes a script and opens it in Terminal; it never runs them itself. Revert backs up each
startup file before it removes the Intelbrew lines, and never overwrites an earlier backup.
Uninstall passes `--path`: without it, a Mac with two Homebrews could lose the wrong one.

## Updating Tankard

One request to GitHub's latest release, only when asked. **Upgrade with Homebrew** passes
`HOMEBREW_NO_UPGRADE_QUIT_CASKS=1`, so brew doesn't quit the app that's running it. Versions must be
three-part (`x.y.z`), or installed copies can't compare them.
