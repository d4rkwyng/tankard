# Changing apps

[Back to architecture](../architecture.md). Everything here can lose someone's app, so read rule 6
there first.

## Adopt Apps

Tankard matches apps in `/Applications` and `~/Applications` with casks, then runs
`brew install --cask --adopt`.

**Where casks come from:** formulae.brew.sh's `cask.json`. In Intelbrew mode, or whenever brew
can't use the API, `CaskTapReader` searches the homebrew/cask tap's files as text for apps on this
Mac, and `brew info` decides on those. Without the tap, the sheet offers **Turn On Apps…**.

**How sure a match is** (`idEvidence`):

| Evidence | Meaning | Result |
|---|---|---|
| match | The cask names the app's bundle ID | Ticked, if only one cask fits |
| vendor | Same developer prefix | Offered, not ticked |
| none | The cask names no IDs | Name only, not ticked |
| mismatch | The cask names other IDs | Not offered; listed under **No cask** |

A self-updating app needs a full match, because brew then adopts it without checking the version.

## Replace with Homebrew's Version

`brew install --cask --force` deletes the app before it moves the new one in, so Tankard makes a
safety copy first.

- **Offered only when** the match is sure, the cask's version is clearly newer, and the cask
  installs exactly one app and nothing else.
- **Before brew runs:** the app is closed and unchanged since the scan, and the copy is compared
  file by file, with its signature. No reliable copy, no run.
- **Afterwards** the copy is deleted only if brew succeeded and a whole app of the cask's version is
  in place. Otherwise it stays, or goes back if the app is missing or broken.
- "Whole" means `Info.plist` and the main program are real files inside the app, not links.
- Leftovers in `replace-backup` are listed at launch and never deleted.
- It doesn't wait for brew's lock.

## Put an app's previous version back

With **Keep the previous version after upgrades** on, `KeptApps` copies an app right before its
upgrade, into `previous-apps/<uuid>` with a `copy.json`. If the copy can't be made, that upgrade is
held. On the same disk a copy is an APFS clone and takes little space.

**After the upgrade**, what happened is read from disk, not from the exit code:

| On disk | The new copy |
|---|---|
| The app didn't change | is dropped |
| A new, whole, well-signed app is in place | is kept, and then the older copy goes |
| Anything else | is kept beside the older one, and a notice says where |

**Put Back** clones the copy next to the app, checks it, and exchanges the two with
`renamex_np(RENAME_SWAP)`, so there's always an app in place. It checks the result, swaps back if
that fails, and only then deletes the newer app and pins the cask. If the app in place has another
bundle ID, nothing is swapped. A journal lets the next launch explain an interrupted one, or a pin
that is missing.

brew's own record still names the newer version. The list shows the version on disk while
`putBackOver` matches that record. **Reinstall** unpins first, because brew won't reinstall a pinned
cask.

## Uninstall an app with its settings and data

brew has no preview for `--zap`, so `CaskZap` builds the list the way brew would and leaves the
removing to brew.

- It reads the cask **as installed**, never the tap's current version. If anything isn't understood,
  the box isn't offered.
- `BrewGlob` expands `*` and `?` as Ruby does, and rejects other wildcards.
- A rule that would reach the home folder, brew's prefix or Tankard's own files is refused.
- The list is read again on the click and right before brew starts. Anything new or worse stops it.
- brew exits 0 even when files stay, so the paths are checked afterwards.

**Stopped at the password:** brew has already moved the app into its Caskroom. `HalfRemovedCask`
sees that on disk, so it also works after a crash. **Put Back in Applications** never replaces an
app. **Finish Uninstalling…** moves the copy aside first. Never use `--force` here: it deletes the
copy before asking for the password.

## App Management

macOS doesn't say whether the permission is granted, so Tankard does what brew does: it writes and
deletes an empty file in an app Homebrew installed. It runs before a change to an app, or when the
user clicks **Check**, never at launch. A block is recognized from brew's or macOS's message.

The permission is tied to the app's signature, so an ad-hoc build needs it again after each rebuild.
