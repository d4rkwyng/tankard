# Tankard Help

Tankard is a Mac app for [Homebrew](https://brew.sh). It shows what you have installed and
what's ready to upgrade, and runs brew when you click, always showing the exact command.
This page describes Tankard 0.9.23.

**Find it fast**

| I want to… | Go to |
|---|---|
| get started | [Quick start](#quick-start) |
| fix a problem | [Common questions](#common-questions) · [Error messages](#error-messages) |
| upgrade, or undo an upgrade | [Upgrade](#upgrade) · [Automatic updates](#automatic-updates) · [Go back to an older version](#go-back-to-an-older-version) |
| hold an update back | [Pin, skip or wait](#pin-skip-or-wait) |
| install or uninstall | [Discover](#install-from-discover) · [Uninstall](#uninstall) · [Adopt apps](#adopt-apps-you-installed-yourself) |
| free up space | [Storage and Clean Up](#storage-and-clean-up) |
| look something up | [Settings](#settings-reference) · [Menus](#menu-reference) · [Glossary](#glossary-homebrew-words-explained) |
| know what it does behind the scenes | [What Tankard runs](#what-tankard-runs) · [Privacy and network](#privacy-and-network) · [Homebrew settings and proxies](homebrew-settings.md) |

## Quick start

### 1. Install

You need macOS 14 Sonoma or later (Intel or Apple silicon) and Homebrew 7.0.13 or newer.

```sh
brew trust --tap d4rkwyng/tap      # once: Homebrew 7 asks you to trust a third-party tap
brew install --cask d4rkwyng/tap/tankard
```

Or download `Tankard.zip` from [Releases](https://github.com/d4rkwyng/tankard/releases),
unzip it and move Tankard.app to Applications.

**No Homebrew yet?** Open Tankard anyway. It shows the command that installs Homebrew (on an
Intel Mac, Intelbrew first). Click **Open in Terminal** and follow the installer. Tankard
continues by itself when Homebrew is ready.

**Homebrew installed by another account on this Mac?** Tankard says whose it is. You can look at
what's installed if that account's Homebrew is open to you. Only the other account can change
packages. Don't run Homebrew's installer again: that takes Homebrew away from the other account.

![Tankard's window when Homebrew isn't installed: the installer command, with Open in Terminal, Copy Command and Check Again](images/help/qs-1-no-homebrew.png)

### 2. First launch

- **Allow App Management** lets Homebrew change apps that belong to another account on this
  Mac. Most upgrades work without it. See [App Management](#app-management).
- **Adopt Apps…** appears when you have apps Homebrew could keep up to date for you.
- **Done** closes the sheet for good.

![The Welcome to Tankard sheet: Allow App Management, Adopt Apps, and Done](images/help/qs-2-welcome.png)

### 3. See what's installed

**Installed** (⌘1) lists every package. ↑ means an upgrade is ready. Click a package for its
details, and everything you can do with it, on the right.

![The Installed list with a package selected: the filter bar, the table and the detail pane](images/help/qs-3-installed.png)

### 4. Upgrade

Click **Upgrade N** at the bottom right for everything that's ready, or ⌘-click a few
packages first to upgrade only those.

![The upgrade sheet during a run: the packages, the command, and brew's live output](images/help/qs-4-upgrade.png)

### 5. Install something new

Open **Discover** (⌘2), search, select a package and click **Install**.

![Discover with a search for jq: the results and the selected package's details with its Install button](images/help/qs-5-discover.png)

### 6. Use the menu-bar icon

The mug shows how many upgrades are ready. While it's on, closing the window keeps Tankard
running.

<img src="images/help/qs-6-menubar.png" alt="The menu-bar panel: the upgrades ready, the last scan, Upgrade All, Check Now, Open Tankard and Quit Tankard" width="300">

### 7. Look back

**Homebrew ▸ History…** lists every brew command Tankard ran, with **Retry** for the ones
that failed.

![The History sheet: each brew command Tankard ran, when, and its result](images/help/qs-7-history.png)

## Common questions

### Why did it ask for my password?

Some apps install or remove system files, so Homebrew needs an administrator password for
them. They show a small lock. Tankard passes the password straight to `sudo` and never stores
it. **Cancel** stops that step and shows a command for Terminal instead. Command-line packages
and automatic updates never ask.

### Why did Upgrade All skip something?

- It **updates itself** (⟳). See [Apps that update themselves](#apps-that-update-themselves).
- You **pinned** it, **skipped** that version, or it's **waiting**.
  See [Pin, skip or wait](#pin-skip-or-wait).
- It **would compile**, and you ticked **Skip packages that would compile**.
- Its new version **needs Linux**: "This update no longer supports macOS".
- It's an app **your remote connection runs on**. See [Working remotely](#working-remotely).
- The app is **open**, and you set it to **Skip it** while it is. See [Upgrade](#upgrade).

Automatic updates skip more: see [Automatic updates](#automatic-updates).

### Why does Homebrew ask me to trust a tap?

A third-party tap holds its author's own code, and Homebrew 7 won't load it until you say so.
Until then its packages show **can't be read** and don't upgrade. Click **Trust Tap…** in the
package's details, but only for an author you trust.

### Why does it say "Installed without a bottle"?

A bottle is a ready-made download. This package was installed without one: it was compiled on
your Mac, or it's a ready-made program from somewhere else. Homebrew doesn't record which.
If a bottle appears later, Tankard offers **Replace with Bottle**.

### How do I undo an upgrade?

Turn on **Settings ▸ Upgrades ▸ Keep the previous version after upgrades** before you upgrade.
Then see [Go back to an older version](#go-back-to-an-older-version).

### Why don't I get notifications?

**Settings ▸ General ▸ Notify me about new upgrades** is off by default. If it's on, check
**System Settings ▸ Notifications**. The first check only records what's already out of date.

### Where did the Dock icon go?

Closing the window leaves Tankard in the menu bar only. Click the mug ▸ **Open Tankard**, or
turn off **Hide Dock icon when the window is closed**.

### Can I use it on a standard (non-administrator) account?

You can always look. If your account can write to Homebrew's folder, you can also manage
command-line packages; anything that needs an administrator password can't run. Tankard checks
at launch and tells you which applies. **Homebrew ▸ Health…** shows it too.

### Where are the logs?

- **Homebrew ▸ History…**: the last 500 commands.
- **Settings ▸ Upgrades ▸ Show Auto-update Log…**: the last 20 automatic runs.
- `~/Library/Logs/Tankard/upgrade.log`: brew's full output.

### How do I uninstall Tankard?

Quit it, then run:

```sh
brew uninstall --cask --zap d4rkwyng/tap/tankard
```

`--zap` also removes its settings, history, restore points and kept app versions. Homebrew
and your packages stay. If you didn't install Tankard with Homebrew, drag it to the Trash, then
delete `~/Library/Logs/Tankard` and everything named `net.mindtricks.tankard` in these
`~/Library` folders: Application Support, Caches, HTTPStorages, Preferences and Saved
Application State.

## The Installed list

| Badge | Meaning |
|---|---|
| **Bottle** (green) | Installed from a ready-made download. With Intelbrew it says whose: **Intelbrew bottle** or **Homebrew bottle**. |
| **Installed without a bottle** (orange) | [See above](#why-does-it-say-installed-without-a-bottle). |
| **Newer than tap** (blue) | Newer than what Homebrew offers now. It's never downgraded. |
| **No bottle yet** (gray) | No bottle for this Mac: a reinstall or upgrade compiles, unless the package downloads a ready-made program. |
| **Cask** (purple) | An app, font or driver. |

| Mark | Meaning |
|---|---|
| `dep` | Installed because another package needs it |
| ⟳ | Updates itself |
| ⚠ | Has a known vulnerability |
| lock | Needs your administrator password |
| orange hammer | The upgrade compiles from source |
| green box | A bottle is available to replace this install |
| orange ⓘ | Mac Pro (Late 2013) on macOS 13 or later only: this Electron app may draw incorrectly. Tankard doesn't change it. |

- **Filters** are above the list: All and Upgrades, and Waiting, Bottle available, Unbottled and
  Newer when something matches. **More** has Vulnerable, Pinned, Installed by you, Has notes and
  Deprecated.
- **Search** (⌘F) matches names and descriptions. You can paste a whole command, such as
  `brew install wget`.
- **Right-click** for the same actions, plus copying names and commands. For an app, **Show in
  Finder** selects the app and **Show Homebrew Folder** opens Homebrew's folder for it.
- **Depends on** and **Used by** in the details show how packages are connected.

## Upgrade

- **Everything:** **Upgrade N** in the window, or **Upgrade All** in the menu-bar icon.
- **Some:** ⌘-click or ⇧-click packages, then **Upgrade N Selected** (⌘U). Esc clears the
  selection.

If something needs your attention first (a package that compiles, an app that will close, a
password), Tankard shows a plan before it starts. **What's Changed** in the plan and in a
package's details lists the release notes for packages that download from GitHub.

**While it runs**

| Button | What it does |
|---|---|
| **Hide** | Keeps going in the background. A button in the status bar brings it back. |
| **Stop After Current** | Finishes this package and skips the rest. |
| **Stop Now** | Stops a download at once. A package being installed finishes first. |
| **Retry** | Runs what failed again. |

If you quit during a run, Tankard asks what to do, and offers the remaining packages next time.

**Packages that compile.** With no bottle for your Mac, Homebrew builds the package itself,
which can take minutes to hours. Tick **Skip packages that would compile** in the plan, or use
**Upgrade N without building from source** in the Upgrades filter.

**Apps that need your password** run last, together, with one dialog. That group can't be
stopped partway. To be asked for each app instead, turn off **Ask for my password once for
apps that need it**.

**Open apps.** Homebrew may quit an app to upgrade it and open it again afterwards. The plan
names the ones it will close.

- If the old version is still running afterwards, Tankard offers **Restart**. It never
  force-quits.
- Apps that watch your keyboard (Raycast, Alfred, Wispr Flow and similar) are asked to quit
  first and stay closed. Open them again yourself; macOS may ask you to allow them again. If
  Tankard can't be sure the app is closed, it holds the upgrade and says what to do.
- To keep apps open, turn on **Settings ▸ Upgrades ▸ Don't quit running apps during upgrades**.
- For one app, set **If it's open** in its details to **Quit it**, **Leave it open** or **Skip it**.
  Upgrade All and automatic updates leave a skipped app out while it is open.

### Apps that update themselves

Apps such as Chrome have their own updater (⟳). Tankard shows their new versions but leaves
them out of Upgrade All, the counts and automatic updates.

- **All of them:** turn on **Settings ▸ Upgrades ▸ Include self-updating apps**.
- **One app:** set **Updates** in its details to **Homebrew updates it**.
- **Just once:** select it and click **Upgrade 1 Selected**.

### Working remotely

Upgrading Tailscale, a VPN or a remote-desktop app can cut you off. While someone is using this
Mac over Screen Sharing:

- Upgrade All leaves those apps out.
- You can still upgrade some, such as Tailscale, one at a time. Tankard asks for the password
  while you're connected; the connection may drop for a moment.
- Others only offer **Upgrade when at this Mac**. Tankard asks again when you're back.

Automatic updates also skip these apps while anyone is connected over SSH. Add your own under
**Settings ▸ Upgrades ▸ Apps your remote connection runs on**.

## Automatic updates

Off by default. Turn on **Settings ▸ Upgrades ▸ Upgrade packages automatically**, then pick a
day, a time, and which versions: all, minor and patch, or patch only.

**When it runs:** Tankard is open (the menu-bar icon is enough), the Mac is plugged in, and
nobody has used it for 10 minutes. A missed run happens at the next chance.

**When it stops:** when it's done, or at the time you set with **Stop upgrading at**. The upgrade
that is running then finishes, and the rest waits for the next run. With an end time, a missed run
waits for the next day (or week) once that time has passed.

**What it skips:**

- packages that would compile, or make something else compile
- pinned, skipped and waiting versions, and packages that would pull one in
- apps that need your password
- apps that are open, unless you chose to leave them open during upgrades
- apps that update themselves, unless you include them
- remote-connection apps while someone is connected
- Tankard itself

**Afterward**, the window shows what was upgraded, what failed and how many were skipped, until you
close the message. **Show Auto-update Log…** says what happened and why. **Snooze** pauses it for a day, a week or
until you turn it back on.

## Pin, skip or wait

| To… | Use | Until |
|---|---|---|
| freeze a package | **Pin** | you click **Unpin** |
| ignore one version | **Skip Version** | the next version |
| let others try new versions first | **Settings ▸ Upgrades ▸ Wait before upgrading** (1, 3, 7 or 14 days) | the days are up |

All three keep the version out of Upgrade All, the counts, notifications and automatic updates.
To upgrade anyway, use **Upgrade Anyway…** on a pinned package (it's pinned again afterwards)
or **Upgrade Now** on a waiting one.

**About waiting:** the time starts when Tankard first sees a version on this Mac. A
command-line package with a known vulnerability doesn't wait. brew in Terminal ignores the
wait, and pulls in outdated dependencies; the plan warns you when that would include a waiting
version.

## Install from Discover

Before you search, Discover shows the 50 most installed packages of the last 30 days (not in
Intelbrew mode). Search covers Homebrew's catalog and every tap you added.

- Packages with a bottle come first. **Has bottle** hides the ones that would compile.
- The details warn you if a package conflicts with one you have, doesn't support this Mac, or
  needs Rosetta 2.
- **Apps (casks) are turned off** appears on an Intelbrew Mac set up without apps. **Turn On
  Apps…** downloads the list once, about 620 MB.

## Uninstall

Select a package and click **Uninstall…**, or right-click a selection for several. Tankard
asks Homebrew what else would go, and shows you before anything is removed.

- **Something still needs it:** that package stays, and Tankard says what needs it. Others you
  selected are still uninstalled.
- **Dependencies nothing else needs** are listed. **Also remove these** is on by default.
- **An app's settings and data:** turn on **Also remove its settings and data** to see exactly
  which files would go, and which are deleted for good rather than moved to the Trash. Quit the
  app first. macOS keeps some app folders unless Tankard has **Full Disk Access**; the result
  says so.
- **You cancelled the password:** the app may already be out of Applications. Use **Put Back in
  Applications** or **Finish Uninstalling…** in its details.
- **"Uninstall finished with a warning"** names what Homebrew couldn't remove, such as a login
  item.

## Adopt apps you installed yourself

**Homebrew ▸ Adopt Apps…** finds apps Homebrew could keep up to date for you. Scanning changes
nothing. Tick the ones you want and click **Adopt**.

- Only sure matches are ticked. Check a **Matched by name only** app before you tick it.
- Some casks have more than one app. Homebrew adopts them all, so Tankard ticks them together.
- **Needs update first** means your version isn't the one Homebrew has. Update the app, then
  **Scan Again**; or click **Replace with Homebrew's Version…**, which keeps your settings and
  makes a safety copy first.
- App Store apps, Apple's apps and apps Homebrew already manages aren't listed.
- In Intelbrew mode it needs apps (casks) turned on. If they're off, the sheet offers **Turn On
  Apps…**.

**Afterwards, Homebrew owns the app:** upgrades replace it, and uninstalling deletes it.

If you stop a **Replace** halfway, Tankard puts the old app back, but Homebrew may think the
new one is installed. The result sheet gives the steps to fix that. Copy the app somewhere safe
first, because one of them deletes it.

## Go back to an older version

Both ways need **Settings ▸ Upgrades ▸ Keep the previous version after upgrades**, turned on
*before* the upgrade. It uses disk space.

**An app:**

1. Quit the app.
2. In **Homebrew ▸ Restore Points…**, choose a point from before the upgrade.
3. Click **Put Back…** next to the app, and confirm.

The app is pinned so it isn't upgraded again. **Reinstall** goes forward to the current
version. Back up anything important first: an older app may not open newer data. Tankard keeps
one older copy per app, and none for apps that use an installer package or install more than
the app itself.

If an app crashes within a day of its upgrade, the window says so and offers **Put Back…** there
(only when Tankard kept the previous version). Tankard looks at the names of the reports macOS
writes in `~/Library/Logs/DiagnosticReports`, never inside them.

**A command-line package:**

1. In **Homebrew ▸ Restore Points…**, choose a point and click **Restore…**.
2. Check the plan, which lists every command. Leave **Pin rolled-back formulae** on.

Not every package can go back, for example one that others depend on. Tankard marks those and
shows the commands to do it by hand.

Tankard saves a restore point before every upgrade and keeps the last 20. **Save Now** makes
one by hand. Restoring never uninstalls what you added since.

## Storage and Clean Up

- **Homebrew ▸ Storage…** shows what uses your disk: apps, command-line packages, downloads, kept
  versions and safety copies. You can remove a kept version there.
- **Homebrew ▸ Clean Up…** shows old versions and downloads Homebrew can delete, then deletes
  them when you confirm. Versions you chose to keep stay.
- **Homebrew ▸ Remove Unused Dependencies…** shows packages nothing needs any more.

## Vulnerabilities, Health and services

- **Scan for Vulnerabilities** checks command-line packages against OSV.dev. A **partial scan**
  means Homebrew couldn't check some of them. Apps aren't checked.
- **Health…** runs `brew doctor` and explains its warnings. It shows commands but doesn't run
  them.
- **Services** (⌘3) starts, stops and restarts background services. For services that run as
  root, it shows the Terminal command. If a service runs from a file that is gone, Tankard says so
  instead of restarting it.
- **Taps…** adds, removes and trusts package sources. A tap can't be removed while something
  from it is installed.

## Brewfiles

A Brewfile lists packages, so you can set up another Mac the same way.

- **File ▸ Export Brewfile…** saves yours, and keeps a backup of a file it replaces.
- **File ▸ Check Brewfile…** shows what a Brewfile lists. **Check with brew…** then finds what
  this Mac is missing, and **Restore Plan…** installs it. A Brewfile is a program, so only
  check one from someone you trust.

## Menu-bar icon and notifications

- Click a package to open it in Tankard, or **Upgrade All** to upgrade in a small window of its
  own. Closing that window doesn't stop the upgrade.
- **Notify me about new upgrades** checks in the background and tells you about new versions.
  Clicking the notification opens the list; nothing upgrades until you confirm.

## Settings reference

**Tankard ▸ Settings…** (⌘,). Every setting has an ⓘ with more.

**General**

| Setting | Default | What it does |
|---|---|---|
| Show Tankard in the menu bar | on | Shows the mug, and keeps Tankard running when the window closes. |
| Show the number of upgrades in the menu bar | on | Off: only the mug, full when upgrades are ready. |
| Hide Dock icon when the window is closed | on | Needs the menu-bar icon. |
| Open Tankard at login | off | If it says "Waiting for approval", allow it in **System Settings ▸ General ▸ Login Items**. |
| Check for new package versions in the background | on | Runs `brew update`. Grayed out if `HOMEBREW_NO_AUTO_UPDATE` is set. |
| Notify me about new upgrades | off | See [notifications](#menu-bar-icon-and-notifications). |
| Check every | 6 hours | 1 to 48 hours, for the two settings above. |

**Upgrades**

| Setting | Default | What it does |
|---|---|---|
| Include self-updating apps | off | Upgrades [apps that update themselves](#apps-that-update-themselves) too. |
| Don't quit running apps during upgrades | off | Apps stay open and run the old version until you restart them. |
| Ask for my password once for apps that need it | on | One dialog for all of them. Apps whose previous version is kept still ask one by one. |
| Wait before upgrading | Off | Holds new versions for 1, 3, 7 or 14 days. |
| Keep the previous version after upgrades | off | Lets you [go back](#go-back-to-an-older-version). Uses disk space. |
| Apps your remote connection runs on | empty | More apps to protect when you're [working remotely](#working-remotely). |
| Upgrade packages automatically | off | See [Automatic updates](#automatic-updates). |
| Stop upgrading at | off | No automatic upgrade starts after this time. |
| Automatically upgrade | All versions | Or minor and patch only, or patch only. |
| Scan for vulnerabilities when refreshing | off | Sends each package's source address and version to OSV.dev. |
| Show new vulnerabilities in the menu bar | off | Adds a ⚠ to the icon. |

**Appearance:** Dark, Light, System (default), Tankard or Dracula.

**Language:** follows macOS. English, German, French, Spanish, Italian, Portuguese (Brazil),
Japanese, Korean and Simplified Chinese. All but English are machine translations.

## Menu reference

| Menu | Items |
|---|---|
| **Tankard** | About Tankard, Check for Tankard Updates…, Settings… (⌘,), Quit Tankard (⌘Q) |
| **File** | Check Brewfile…, Export Brewfile… |
| **Edit** | Find (⌘F) |
| **View** | Installed (⌘1), Discover (⌘2), Services (⌘3) |
| **Homebrew** | Refresh (⌘R), Upgrade All… (⇧⌘U), Upgrade the selection (⌘U), Scan for Vulnerabilities, Health…, History…, Storage…, Clean Up…, Remove Unused Dependencies…, Taps…, Adopt Apps…, Restore Points…, Revert to Standard Homebrew… (Intelbrew only), Uninstall Homebrew… |
| **Help** | Tankard Help, Homebrew Words Explained, Tankard on GitHub, Report an Issue… |

**Revert** and **Uninstall Homebrew** ask you to type a word, then open Terminal with the
commands and wait for Return. Uninstall Homebrew removes every package too.

## App Management

macOS can stop one app from changing another. You need this permission only for apps that belong
to another account on this Mac, and sometimes to put an app back in Applications.

1. Turn on Tankard in **System Settings ▸ Privacy & Security ▸ App Management**.
2. Click **Relaunch Tankard**: macOS applies it only after a restart.
3. Click **Run Again** if Tankard offers to finish what you were doing.

## Error messages

| Message | What to do |
|---|---|
| **Homebrew isn't installed** / not found | Tankard looks only in `/opt/homebrew` and `/usr/local`. Install Homebrew from this screen. |
| **Homebrew on this Mac belongs to** another account | Log in to that account to install, upgrade or remove packages. Don't install Homebrew again. |
| **Homebrew isn't working** | brew is there but doesn't run. Reinstalling from this screen usually fixes it. If another account installed it, log in there instead. |
| **Homebrew is too old to preview what an uninstall removes** | Click **Update Homebrew**, then try again. |
| **Waiting for another Homebrew command to finish…** | brew is running somewhere else. Tankard waits up to 15 minutes, then continues by itself. |
| **Another Homebrew command is running** | It waited 15 minutes and gave up. Let the other one finish, then **Retry**. |
| **Another Homebrew run was installing it** | The same package was being installed elsewhere. Wait, then **Retry**. |
| **A download didn't match its checksum** | **Refresh**, then **Retry**. |
| **Homebrew couldn't reach the network** | Check your connection, VPN or [proxy](homebrew-settings.md#proxies), then **Refresh**. |
| **brew.env tells Homebrew to install apps in** another folder | Adopt would make a second copy there, so it doesn't start. See [Homebrew settings](homebrew-settings.md#brewenv-settings-that-change-how-tankard-works). |
| **Another app is now where** yours was | Put Back would delete that app. Move it somewhere else, then try again. |
| **macOS blocked changing an app** | See [App Management](#app-management). |
| **sudo: a terminal is required** (in the log) | Run the command the sheet shows in Terminal. |
| **An older copy of Tankard is still running** | Click **Show Older Copy**, close what's open there, and quit it. |
| **Tankard can't be opened** | Only for builds someone else made: releases are signed and notarized. On macOS 15 or later, use **Open Anyway** in **System Settings ▸ Privacy & Security**. On macOS 14, right-click the app ▸ **Open**. |

Something else? **Help ▸ Report an Issue…**, with what **History…** or `upgrade.log` says.

## Privacy and network

No telemetry, no account. Tankard itself connects only for:

| What | Where | When |
|---|---|---|
| Package catalog and install counts | formulae.brew.sh | You open Discover or Adopt Apps. It downloads the lists for every package, so nobody learns what you look at. Not in Intelbrew mode. |
| Download sizes | The download's own server | Something downloads, to show progress |
| What's Changed | api.github.com | You click it. GitHub learns which project you looked up. |
| Check for Tankard Updates… | api.github.com | You choose it |
| Intelbrew build times | github.com | A compile warning shows, in Intelbrew mode |

Homebrew makes its own connections: `brew update` and downloads, as in Terminal, and OSV.dev for
a vulnerability scan (each package's source address and version). To turn off Homebrew's
analytics, set `HOMEBREW_NO_ANALYTICS=1`; see [Homebrew settings](homebrew-settings.md).

## What Tankard runs

Packages change only when you click, or with automatic updates on. Tankard never runs anything
as root; the only `sudo` command it starts is `sudo -k`, which forgets a cached password.

| You click | Tankard runs |
|---|---|
| Refresh, Check Now | `brew update` |
| Upgrade | `brew upgrade --formula\|--cask <name>` |
| Install | `brew install --formula\|--cask <name>` |
| Reinstall | `brew reinstall --formula\|--cask <name>` |
| Replace with Bottle | `brew reinstall --force-bottle --formula <name>` |
| Uninstall | `brew uninstall --dry-run`, then `brew uninstall --formula\|--cask <name>`; with settings and data, `--zap` |
| Adopt | `brew install --cask --adopt <name>` |
| Replace with Homebrew's Version | `brew install --cask --force <name>` |
| Pin, Unpin | `brew pin`, `brew unpin` |
| Clean Up | `brew cleanup` |
| Remove Unused Dependencies | `brew autoremove` |
| Start, Stop, Restart a service | `brew services start\|stop\|restart` |
| Add, Remove, Trust a tap | `brew tap`, `brew untap`, `brew trust --tap` |

Names include the tap, such as `homebrew/core/jq`. Upgrades, installs and reinstalls download
first with `brew fetch` when they can. Everything else Tankard runs only reads:
`brew info`, `outdated`, `doctor`, `config`, `missing`, `vulns`, and previews. One exception:
keeping a package in Remove Unused Dependencies marks it as installed by you (`brew tab`).

## Glossary: Homebrew words explained

| Word | In plain words |
|---|---|
| **Homebrew (brew)** | A free tool that installs and updates software on your Mac. Tankard is a window onto it. |
| **Package** | Anything Homebrew installs. |
| **Formula** (plural *formulae*) | A command-line tool or library, like `wget` or `python`. |
| **Cask (app)** | A regular Mac app, font or driver. |
| **Bottle** | A ready-made download of a formula for your kind of Mac. Installs in seconds. |
| **Poured** | Installed from a bottle. |
| **Installed without a bottle** | Compiled on this Mac or installed from another ready-made download. Filters call these **Unbottled**. |
| **Compiles** | Your Mac builds the program itself. It can take minutes to hours. |
| **Dependency (dep)** | A package another package needs. Homebrew installs it automatically. |
| **Unused dependency** | A dependency nothing needs any more. Safe to remove unless you use it yourself. |
| **Installed by you** | A package you asked for, not one pulled in as a dependency. |
| **Tap** | A catalog of packages. Third-party taps run their author's code. |
| **Pinned** | Frozen at its version until you unpin it. |
| **Keg** | One installed version of a formula, in its own folder. |
| **Keg-only** | Installed, but typing its command in Terminal won't find it. Usually to avoid clashing with macOS's own copy. |
| **Restore Point** | A record of what was installed, saved before each upgrade. |
| **Intelbrew** | A version of Homebrew that still provides bottles for Intel Macs. |
