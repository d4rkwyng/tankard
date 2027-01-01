# Changelog

All notable changes to Tankard. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Tankard uses [semantic versioning](https://semver.org/). Each release's notes on GitHub
are its section below (`Scripts/changelog-section.sh`).

## [Unreleased]

## [0.9.23] - 2027-01-01

### Fixed
- **Restart no longer leaves a service stopped.** If a service was started from a file that is gone, Restart stopped it and couldn't start it again. For Homebrew's own temporary files it now restarts normally; for a file of yours, Tankard tells you first.
- **Your own damaged Homebrew is offered for repair,** also when another account has a second Homebrew on the Mac.
- **Unpin and Uninstall says why it stopped** when the package was unpinned but not uninstalled.
- **An uninstall that was still running when you clicked Quit Anyway is recorded as an uninstall.** The next launch called it an upgrade.
- **Adopt doesn't install a second copy** when `HOMEBREW_CASK_OPTS` in brew.env sends apps to another folder. Tankard says so and adopts nothing.
- **The Terminal commands for going back to an older version work for more packages:** those from other taps, and those with an @ in their name, such as `openssl@3`.
- **Put Back is more careful.** If it can't put the app back, it no longer pins the cask. A copy left over from an interrupted upgrade keeps its record, copies aren't cleaned up while one is being put back, and if Tankard closes before the pin, it tells you.
- **Stop After Current also stops the retries** of apps that share one password.
- **Tankard says when an upgraded package was left unlinked** or without a step that needed your password, and why no password was given: you cancelled, the screen locked, or the dialog didn't open.
- **A standard user's upgrade plan lists only what that account can upgrade.**
- **Automatic upgrades report more accurately.** Dependencies that were already upgraded aren't listed as skipped, an old run isn't shown as new when the log can't be read, and a crash right after Homebrew reopens an app counts.
- **Remove Unused Dependencies and uninstall keep packages you asked for by name in an older version,** and those whose reason Homebrew didn't record.
- **A half-removed app is found when its cask has since renamed the app.**
- **The list of settings to delete with an app includes more of its background services.**
- **Clean Up lists the npm and pnpm caches** it already counted.
- **Brewfiles:** Go, Cargo and other packages get their right names from current Homebrew, and a tap address Tankard can't read is no longer taken for the usual one.
- **Services shows the state after Start, Stop or Restart,** also when an older read was still running.
- **Tankard warns when a formula needs another kind of Mac or an older macOS.**
- **Bottle answers are right in more cases:** an Intel Homebrew with its packages inside its own folder, a tap whose file runs a compiler, and dependencies and versions that differ by macOS version in Discover.
- **A cask pinned in Terminal shows as pinned** without a Refresh.
- **Download progress for apps is back with Homebrew 7.0.23 and later,** which names unfinished downloads differently.
- **If Intelbrew was turned on or off outside Tankard, Tankard reads your packages again** before it installs or upgrades.
- **Opening Tankard while Homebrew is still being installed waits for it** the first time too.

## [0.9.22] - 2026-12-31

### Fixed
- **Put Back… in the crash notice works.** The button did nothing you could see. It now opens the confirmation, also when you have no restore points.
- **Put Back never deletes a different app.** If another app has taken the place of the one you put back, Tankard stops and says so.
- **Background checks keep working after Stop Now.** Stopping an automatic upgrade also cancelled every later check until Tankard was opened again.
- **Cancel means cancel in the uninstall and upgrade windows.** If you clicked **Uninstall** or **Upgrade** and then **Cancel** while Tankard was still looking, it could go ahead.
- **Tankard warns when a stopped or half-undone upgrade left an app missing.** This also works when Homebrew tried to put the old app back and couldn't, and in automatic upgrades.
- **Stop Now lets Remove Unused Dependencies finish the package it is on,** as it does for an uninstall.
- **After Stop Now, a package that Homebrew finished counts as done.** Automatic upgrades listed it as skipped, and a reinstall or uninstall was shown as stopped.
- **Automatic upgrades leave an open keyboard or window tool alone,** also when you open it after the run has started.
- **Automatic upgrades keep to their end time.** Moving it earlier during a run works, a download stops on time after the Mac was asleep, and nothing starts if the time comes while an app is being copied.
- **Pasting `homebrew/cask/<name>` opens the app,** not a command-line tool with the same name.
- **Adopt keeps the apps of one cask together.** Some casks have more than one app, and Homebrew adopts them all. Tankard now ticks them together and names each one before you confirm.
- **Tankard doesn't suggest reinstalling a Homebrew that belongs to another account** when it isn't working. That would take it away from that account.
- **Install from a Brewfile no longer reinstalls packages that only need linking.**
- **Exporting a Brewfile says so when Homebrew couldn't list its contents.** It reported success with zero packages.
- **Tankard finds your apps when `HOMEBREW_CASK_OPTS` has `appdir=` without dashes,** which Homebrew accepts.
- **On a Mac with two Homebrews, Tankard no longer opens with the other one's package list.**
- **Uninstall respects `HOMEBREW_NO_CLEANUP_FORMULAE`.** Packages on that list, and what they need, are no longer offered under **Also remove these**.
- **Going back from Intelbrew to standard Homebrew is complete.** A leftover copy of Intelbrew's package list kept Intelbrew on.

## [0.9.21] - 2026-12-30

### Added
- **Tankard tells you when an app crashes after its upgrade.** If an app crashes within a day of being upgraded, the window says so. With **Keep the previous version after upgrades** on, **Put Back…** is right there. Tankard looks only at the names of macOS's crash reports and never opens one.
- **Automatic upgrades can stop at a set time.** Turn on **Stop upgrading at** in Settings ▸ Upgrades. An upgrade that is running finishes; what's left waits for the next run. A missed run no longer starts outside those hours.
- **A summary after automatic upgrades.** The window shows what was upgraded, what failed and how many were skipped since you last closed it.

### Changed
- **Tankard continues by itself after you install Homebrew.** On a Mac without Homebrew, the first screen now notices when the installer in Terminal is done. Check Again is still there. A new Homebrew with no packages points you to Discover.
- **The upgrade plan marks each app it will close** with a warning icon in the list, and one line explains the icon. It used to list the apps' names in a sentence.

### Fixed
- **Tankard no longer says Homebrew isn't installed when another account on the Mac has it.** It says whose Homebrew it is and doesn't offer the installer, which would take Homebrew away from that account. An administrator who can only look at another account's Homebrew is now told so before trying to change something.
- **Going back to Tankard while Homebrew was still installing** showed "Refresh failed" and an empty list. Tankard now waits for the installer.
- **On an Intel Mac, Tankard notices more of the Homebrew commands running in Terminal.** It looked for them only in the folder Homebrew uses on Apple silicon Macs, and otherwise relied on Homebrew's locks.
- **Tankard no longer forgets your choices when it can't see every package.** If Homebrew left an installed package out of its list, or a package folder was missing, Tankard could take the shorter list as complete and drop **Skip Version** and waiting dates for the packages it didn't see.
- **Uninstall lists everything Homebrew will remove, also for a package with several versions.** With Homebrew's autoremove turned on in brew.env, dependencies that only the newest version needed were removed without being listed.
- **A rollback is no longer refused because of a brew.env line that doesn't count.** With `HOMEBREW_NO_AUTOREMOVE=0` in one brew.env and `=1` in a later one, Homebrew uses the later one. Tankard now does too.

## [0.9.20] - 2026-12-29

### Added
- **Choose what an upgrade does with an app that is open.** Select an app and set **If it's open** in its details: **Quit it**, **Leave it open**, or **Skip it**, which leaves the app out of Upgrade All and automatic updates while it is open. The upgrade plan names the apps it left out. Default follows "Don't quit running apps during upgrades", as before.

### Fixed
- **An app you put back shows its real version in the list.** After Put Back, the list could show Homebrew's newer version instead of the one on disk: on macOS 14 right away, and on any macOS when Tankard was reopened soon after. Details then also had no Reinstall button.
- **Uninstalling several packages no longer stops because of one.** When something installed still needs one of them, Homebrew refused the whole list. Now that package stays, Tankard says what needs it, and the others are uninstalled. An app and the formula it needs can be removed together.
- **Turn On Apps takes you back to Adopt Apps.** After **Turn On Apps…** finished, you had to open Adopt Apps again yourself. Adding a tap also no longer says "1 bottle".
- **Esc closes only What's Changed.** On macOS 26, one Esc closed the release notes and the upgrade plan behind them.
- **The upgrade plan says why it got shorter** when you skip an app it had already left out.
- **Uninstall shows that it is working.** After you click Uninstall, Tankard asks Homebrew what else would go. The bottom of the window now says so, with **Stop**. A second uninstall in that moment used to replace the first without a word; now it asks you to wait.
- **Tankard says so when an uninstall can't start** because Homebrew got busy while Tankard was checking or you were confirming.
- **Restore Points explains itself in your language.** The reasons a rollback did not run were only in English, and a restore that couldn't start after a Tankard upgrade talked about a run that never happened.
- **No leftover file next to your Brewfile.** Quitting Tankard during an export could leave a hidden temporary file there. The next export of that Brewfile removes it.
- **VoiceOver reads less noise.** It no longer reads the names of decorative pictures or a "bullet" before each release note, and Put Back, Reinstall, Remove and Show in Finder say which package they are for.

## [0.9.19] - 2026-12-28

### Changed
- **Show in Finder shows the app itself.** Right-click an app (cask) in Installed and **Show in Finder** selects it in Applications. It used to open Homebrew's own folder for the app, which is now **Show Homebrew Folder**.

### Fixed
- **Adopt Apps works in Intelbrew mode.** It needed Homebrew's online app list, which Intelbrew turns off, so it only showed an error. It now reads the casks already on this Mac. When apps (casks) are turned off there, it says so and offers **Turn On Apps…**.

## [0.9.18] - 2026-12-26

### Added
- **An app's previous version can be put back.** With "Keep the previous version after upgrades" on, Tankard copies an app (cask) before upgrading it and keeps one copy. Restore Points then shows **Put Back…** next to it: quit the app, confirm, and the older version goes back in and is pinned. If the copy can't be made, that app's upgrade waits and says why. Casks that run an installer or install more than an app are upgraded as before, without a copy.
- **Homebrew ▸ Storage… shows what uses your disk.** The total is on top, then apps, command-line packages (old versions apart), the download cache with what Clean Up would free, the previous versions of apps Tankard keeps, and the safety copies from Replace with Homebrew's Version. Click a package to select it in Installed. A kept previous version can be removed there, after a confirmation. A small line shows the total after each of the last 50 upgrade runs.
- **Wait before upgrading.** Settings ▸ Upgrades can hold each new version for 1, 3, 7 or 14 days, so its first problems can show before you have it. The wait starts when Tankard first sees the version on this Mac. Until then the version stays out of Upgrade All, the counts, notifications and automatic updates; the filter bar shows how many are waiting, and a package's details say until when, with Upgrade Now. A command-line tool with a known vulnerability doesn't wait. Off by default.
- **See what's changed before you upgrade.** A package that downloads from GitHub has a **What's Changed** link in the upgrade plan and in its details. It lists the release notes between your version and the new one, with links to the full pages. Tankard asks GitHub only when you click, because the request tells GitHub which project you looked up.
- **Uninstalling an app can also remove its settings and data.** The uninstall sheet for one app (cask) has a box, **Also remove its settings and data**, off each time. Turn it on to see the files Homebrew would remove that are on this Mac, which go to the Trash and which are deleted for good, and what else Homebrew would do, such as stopping a background service. Tankard looks again when you click Uninstall and right before Homebrew starts; if the list grew, nothing is removed and you see the new list.
- **Discover starts with the most installed packages.** Before you search, it shows **Most installed this month**: the 50 packages with the most installs in the last 30 days, from the counts Discover already downloads. The kind and bottle filters apply. Typing a search replaces the list, and clearing it brings the list back. Not in Intelbrew mode.
- **An uninstall that couldn't remove everything says so.** Homebrew reports success even when macOS didn't let it remove a login item, or a file stayed behind. The window now says **Uninstall finished with a warning** and names what is left.

### Fixed
- **On macOS 27, Tankard can tell again whether an open app restarted after its upgrade.** Every app that was open ended as "Couldn't check whether … restarted after the update", because macOS 27 reports a running app's version in a new format. An app still on its old version now gets its Restart button, and one that restarted is not mentioned.
- When Tankard can't tell whether an open app is on its new version, the upgrade ends as complete, with one small line naming the apps to reopen. It used to change the title, add a count and show a warning for each app.
- Upgrading Tankard along with other apps no longer adds a restart line for Tankard itself. Relaunch Tankard is the one to use.
- **The first click on a search result selects it.** After typing in the search field of Installed or Discover, the first click on a row only left the field, and a second one was needed.
- **An uninstall stopped at the password says what is left, and gives a way on.** Homebrew takes an app out of Applications before it asks for the password for its settings and data. After a Cancel, a wrong password or a crash, the app is in Homebrew's own folder, and uninstalling it again fails. The finished window and the app's details now say so, with **Put Back in Applications** and **Finish Uninstalling…**. Putting it back never replaces another app and doesn't bring back settings that were already removed.
- **An uninstall that left a background service behind no longer says "complete".** When you cancel the password, Homebrew can uninstall the app without its service. The window now says **Uninstall finished with a warning**.
- The uninstall sheet says that macOS may also ask about data from other apps and the Desktop and Downloads folders. When an app's folder in ~/Library/Containers stays, the result says that Full Disk Access is most likely what is missing.
- **No "Reopen … to be sure of using the new version" for an app that is already the new one.** It appeared while the new app was waiting for your answer to "is an app downloaded from the Internet".
- "Allow Tankard to update apps" says what needs the permission: apps that belong to another account on this Mac, and putting an app back. Most upgrades work without it.
- **The upgrade plan names only the open apps Homebrew will close.** It said every open app "will be closed and opened again", but Homebrew closes an app only when its cask says how. The others keep running their old version, and the plan now says that, with Restart after the upgrade as before.
- **Upgrades that download a ready-made program are counted.** "37 upgrades ready" could be followed by numbers that added up to 35.
- The plan no longer says "Bottle" for a package that has none and downloads a ready-made program.
- **A security check that checked nothing no longer looks clean.** When Homebrew couldn't check any of the installed packages, the Vulnerable list said "No known vulnerabilities". It now says "No packages checked", and a failed check no longer shows a checkmark.
- Notes from Homebrew no longer show color codes such as `[32m`.
- Stop Now works on the first click while the password dialog is open.
- A row's note that has room for only a word ("Upgrade…") shows as an icon, with the whole text in its tooltip.
- VoiceOver reads the name of the "Apps your remote connection runs on" field in Settings.
- Settings > Upgrades no longer shows a lone "Off" line and a warning about the menu-bar icon while automatic updates are off.

## [0.9.17] - 2026-12-24

### Fixed
- **Refresh no longer switches Homebrew itself to Intelbrew's copy.** On a Mac with Intelbrew's packages and the standard Homebrew program, any `brew update` Tankard ran moved Homebrew to `d4rkwyng/brew` without saying so. With Homebrew's developer mode on, that went back to an old version. Tankard now leaves Homebrew's source alone unless your own settings name Intelbrew's copy.
- **Opening Tankard soon after an install or uninstall no longer reads every package again for nothing.** The saved list kept its time in whole seconds, so a change made just before the list was read could look newer than the list.
- **Quitting during a vulnerability scan stops the scan.** It used to keep running after Tankard quit. Opening Tankard again within that time said "Homebrew is busy", waited for the scan to end, and read every package again. Measuring package sizes stops the same way.
- **A rollback that is cut off says so.** A rollback removes the newer version, then links the older one. If it was stopped in between, or Homebrew couldn't link the older version, the package's commands could stop working in Terminal with no explanation. The restore sheet now names the package and the command that links it. If Tankard quit in the middle, it says so the next time it opens.
- **A download's total size is asked for again if the first request fails.** On a poor connection one timeout left the whole download without a total or a percentage.
- **An automatic update no longer lets brew quit an open app because of a brew.env setting.** An empty or "off" `HOMEBREW_NO_UPGRADE_QUIT_CASKS` in brew.env beats the one Tankard passes. Automatic runs now skip a cask while its app is open, and look again right before each one.
- **A restore point is tied to the Homebrew it was saved from.** On a Mac with both `/usr/local` and `/opt/homebrew`, a point saved in one could roll back packages in the other. Points saved before this version can still be restored as before.
- **Replace with Homebrew's Version stops when brew.env sends apps to another folder.** With `--appdir` there, brew could overwrite a different copy of the app than the one Tankard had made a safety copy of.
- **A proxy set inside a shell function your profile never calls is no longer passed to brew.**
- **The first refresh after turning Intelbrew on or off uses the new setting.** It ran `brew update` with the mode saved in the last session.
- **Retry in History does what the button it stands for does.** Retrying a failed `brew update` clears "Last refresh failed", and retrying a service that now belongs to root shows the `sudo` command instead of failing again.
- **Remove Tap stops when taking away the tap's trust fails.** It used to remove the tap anyway.
- **Continue Without It on the App Management page keeps the uninstall's last check** of each dependency it is about to remove.
- **Upgrade All in a notification waits for a slow first read** instead of doing nothing after 30 seconds.
- **Upgrade with Homebrew for Tankard itself waits until Homebrew has the version you were shown.** It could install an older one.
- The Services tab reads the list again after packages change, so an uninstalled service no longer stays there.
- A pin or unpin shows even when the list can't be read right after it.
- Automatic updates follow the Mac's time zone when it changes.
- A skipped version is kept when `brew outdated --greedy` answers with a list that leaves out casks it should have.
- `tankard status` no longer counts a cask that is newer than its tap twice.
- **A held upgrade says what to do.** When Tankard can't tell whether an app such as Karabiner-Elements is open, it gives the Terminal command for that cask, with its tap, and the text can be selected. A run where everything was held is titled "Upgrade held", not "Upgrade complete".
- **A skipped version stays skipped when Homebrew renames the package**, or offers an older version for a while and then the skipped one again.
- **"Upgrade when at this Mac" is remembered after you quit Tankard.** The upgrade is offered the next time you bring Tankard forward at this Mac, and never starts by itself.
- The "Tankard upgraded…" notification leaves out packages that a brew in Terminal had already upgraded.
- Restore Points says a tap is no longer in use, not that it was removed, when its last package was uninstalled.
- **History includes an install you left running with Quit Anyway.** The next launch checks how it ended and adds it.
- **The upgrade plan says when an app's upgrade will be held.** For an open keyboard app such as Karabiner-Elements, you only found out in the result.
- **A safety copy that was cut short is no longer called a safety copy.** If Tankard quit while copying an app for Replace with Homebrew's Version, the next launch now says the copy isn't complete.
- **Restart keeps a service's own file.** A service started with `brew services run --file=` was restarted with the formula's file instead.
- **The menu-bar panel notices changes made in Terminal.** It kept offering a package you had just pinned or upgraded there.
- **After Quit Anyway, the next launch reports every app of a password group.** It checked only the one being upgraded when Tankard quit.
- **Connecting remotely while Tankard checks App Management** now shows the upgrade plan again, with the apps your connection depends on left out or named. The upgrade used to start without saying so.
- **Clean Up stops if brew.env changed while it waited** for another brew command, when the change affects what it would remove. It used to go ahead with the new settings.
- **A failed background check for new versions is noted** in the tooltip of "Updated…" at the bottom of the window. It was only in the log.
- **An upgrade that fails because of a package you pinned says so**, and tells you to unpin it. It showed only "failed".
- **Two running copies of Tankard keep each other's History**, and an older version no longer strips details a newer one saved there.
- **Remove Unused no longer starts again by itself after waiting for another brew command.** What is unused can change during that wait, so it could have removed packages that weren't in the list you confirmed. It now stops and says brew was busy.
- **Clean Up notices when Homebrew's download cache is moved** by a changed link, and shows a new preview or stops. Its sheet also says that Homebrew can remove leftover downloads the preview doesn't list.
- **The password dialog closes if Tankard is force quit or crashes.** It used to stay open for up to five minutes.
- An update that turns out to need Linux is marked orange in the result, not red: nothing broke, and the version you have still works.
- Settings says "Check for new package versions in the background", so it isn't mistaken for Tankard's own updates. In Discover, the tooltip shows the whole list of taps when it doesn't fit.

## [0.9.16] - 2026-12-22

### Added
- **A cask upgrade that leaves the old app running now says so and offers Restart.** When brew exits 0 but the app that was already open is still the old version (or its system extension is), the finished sheet says "Upgrade finished; restart needed" and, for each app, "Updated. Restart <App> to finish updating." Restart quits the app the way Quit does and opens it again. It never force-quits. If the app does not quit in about 20 seconds, Tankard says "<App> didn't quit; restart it yourself." and leaves it running. The upgrade still counts as installed in History.
- While any remote session is detected, Tailscale and the other connection-critical apps get no Restart button. The sheet says "Restart <App> when you're at this Mac." Tankard checks again at the moment you click, and refuses if someone is connected.
- With "Don't quit running apps" on, the upgrade plan says when a target's app is open: "<App> keeps running during the upgrade and will keep running the old version until you restart it."
- **Standard user accounts are recognized at launch.** Tankard checks whether this Mac account is in the `admin` group and whether the active Homebrew prefix, Cellar, Caskroom and repository are writable. An administrator account is unchanged. A standard account whose Homebrew folder is writable can still manage formulae; the window, Health and first-launch setup say that administrator (`sudo`) operations cannot run. A standard account whose Homebrew folder is missing, unreadable or not writable can still browse installed packages when brew runs, and Tankard explains how to switch to the administrator account that owns Homebrew or use a prefix this account owns. Refresh then re-reads the list without running `brew update`. Tankard does not ask a standard account to set up a password helper for `sudo`.
- Discover and package details now show Homebrew safety metadata that `brew info --json=v2` and formulae.brew.sh already publish: a warning before install when `conflicts_with` names an installed package (or another package in the same install), a notice when a formula or cask is Linux-only or unsupported on this macOS or CPU, a Rosetta 2 notice on Apple silicon, and a note when a formula defines a `post_install` step. Caveats appear in Discover details when Homebrew provides them.

### Upgrades & Auto-Update
- A pinned formula or cask with an upgrade can be upgraded once from the detail pane or the right-click menu with **Upgrade Anyway…**. Tankard unpins it, runs the normal upgrade, and pins it again at the new version, including when the upgrade fails or is stopped. Upgrade All, Upgrade Selected, and automatic updates still leave pinned packages out.
- Snoozing auto-update now stops an in-flight automatic run from starting further downloads or upgrades. The download or upgrade already underway finishes first.
- **Stop Now** stops at safe points. `brew update` and a download stop at once and skip the rest of the queue. While a package is being installed, upgraded, reinstalled, or uninstalled, Stop Now lets that package finish and starts nothing after it. The sheet, log, and interrupted-run journal show which packages finished and which were stopped. Automatic updates offer the same Stop Now.

### Uninstall, Services & Brewfile
- Installed packages can be multi-selected; the context menu offers **Reinstall** and **Uninstall** for one package or a selection, using the same confirmation, dry-run, password, and queue path as a single uninstall.

### UI, Notifications & Reliability
- If first-time setup never finished (quit, a failed Homebrew read, or Homebrew installed after the first launch), the Welcome sheet comes back on the next normal launch, including a relaunch that opens from the status cache. Completing setup still closes it for good.

### Fixed
- **A hung auto-update download no longer holds the automatic run.** Prefetch `brew fetch` is stopped after an hour, the same bound as an upgrade step. The timeout is recorded in the Auto-update log, the subprocess is cancelled, and each upgrade still downloads what's missing itself so later work can proceed.
- **Quitting during an automatic update's download now asks first.** Cmd-Q while auto-update is fetching packages used to terminate Tankard immediately. The quit guard now intercepts that download the same way it does an upgrade step. **Quit Now** cancels the download, records the interrupted run, and leaves the slot open for the next automatic run.
- **A second Quit while Stop After Current and Quit is waiting no longer kills the in-flight Homebrew step.** After that choice, Tankard waits for the current package to finish before it terminates. A second ⌘Q during the wait keeps waiting instead of skipping the quit guard. If Stop Now is holding, the question can be asked again so Quit Anyway stays available.
- **A corrupt History or Auto-update log is kept even when the backup copy cannot be made.** A missing file still starts empty and saves new entries. A temporary permission or I/O error still leaves the stored file unchanged. Corrupt JSON is copied aside before a new file is written; if that copy cannot be made, the original stays in place and later saves do not replace it.
- **A hung pin, service, or other one-off Homebrew command no longer blocks the queue.** Tankard stops a quick action after 60 seconds, or when you click **Stop**, reports the timeout in the window and in History, and lets later commands run. A `brew services restart` of a service that never exits (`ExitTimeOut 0`) used to leave `quickAction` set so every later command refused to start.
- **Bottles-only upgrades follow a dependency that is already on the old receipt.** When a bottled formula's installed receipt and new version both name the same dependency, auto-update and **Upgrade without building from source** still open that dependency's own receipt. A current mid-graph formula can hide an outdated child with no bottle, including older reports whose `runtime_dependencies` are null and fall back to non-recursive declared names.
- **A restore rollback never uninstalls the version it is putting back, or the last remaining keg.** Right before `brew uninstall`, Tankard lists the live Cellar kegs and reads the `opt` link. The uninstall is refused when only the restore target is left, when `opt` already points at that target, or when another keg appeared after the last refresh. The same live check runs again immediately before every start of brew, including a retry after waiting for Homebrew's lock.
- **Source badges stay inside the Source column.** Longer labels such as "Installed without a bottle" no longer overflow into Size. The badge truncates with an ellipsis, hovering shows the full label, and the column is wider so that label fits at the default window size.
- **pkgconf no longer shows a bottle-available warning next to the note that Tankard leaves it unbottled.** When the available bottle is for another macOS version (for example sonoma / macOS 14), Homebrew rebuilds pkgconf on this macOS after upgrades. The inspector now says that, without claiming the keg was built from source, and pkgconf stays in the Unbottled filter.
- **Skip Version is kept when a tap loses trust.** Untrusting a tap (or Homebrew treating it as untrusted) no longer drops the skipped versions of packages from that tap. If Homebrew still lists a cask from the installed copy, or cannot read the package, the skip stays and applies again when the tap is trusted. Don't Skip, an upgrade to that version, a newer offer, and uninstalling the package still clear it.
- **Proxy settings are parsed and masked more carefully.** Health, logs, and brew's output hide a proxy password even when it contains `@`, `:`, or `/`, when the host is a bracketed IPv6 address, or when the URL has no scheme. Empty or whitespace-only proxy values are treated as unset and are not passed to brew. Names stay case-sensitive, matching Homebrew (`HTTP_PROXY` and `NO_PROXY` are still not passed). Invalid values do not crash Tankard and are not rewritten, so traffic is not sent to a misread host.
- **A restore confirmation stays bound to the restore point that opened it.** Switching the list or saving a new point keeps that confirmation, and confirming restores that same point. Canceling and opening Restore… again pins the new confirmation to the point chosen then.
- **Upgrade without building from source now checks dependencies.** The Upgrades filter's bottle-only plan used each outdated package's own bottle, so a bottled formula could still install or upgrade a dependency that has to compile. The plan now uses the same dependency graph as auto-update and holds that formula out, naming the dependency that would compile.
- **A formula that downloads a prebuilt binary is no longer labeled as compiling from source.** Third-party formulae such as tart and mlx-serve have no bottle because they install a release archive, not because Homebrew would compile them. Tankard now treats a missing bottle plus a prebuilt download (release URL, no build dependencies, and no compile step in the formula) as "installs without a bottle", and keeps "will compile from source" for unbottled formulae that declare build dependencies or otherwise build.
- An interrupted upgrade no longer offers a same-named formula or cask on the next launch. The run journal now stores and matches package identity (kind plus qualified name), so a formula named `foo` cannot resume as the cask `foo`. Journals that recorded only `fullName` still load; a legacy name shared by both kinds is offered only when that name was listed twice.
- **A failed cask upgrade that already moved the app out of Applications now says so.** Homebrew's `start_upgrade` copies the app into `Caskroom/<token>/<old-version>/` and removes it from Applications before the upgrade is marked started. If a later step then fails (for example a Binary unlink whose password dialog was cancelled), Homebrew skips its revert, and Tankard previously reported only a generic failure. The failure sheet now warns that the app may have been removed from Applications, shows the Caskroom backup path from the log, and tells you to move that copy back or use Reinstall. Retry is not offered for that step: `brew upgrade` fails while the backup is still in Caskroom.
- A pasted `brew uninstall` (and the `rm` / `remove` aliases) now opens the same confirmation as **Uninstall…** and asks `brew uninstall --dry-run` before anything is removed. Extra autoremove packages are listed with Cancel as the default, and a dry run that fails or cannot be read refuses the uninstall.
- **The foreign password-helper check now reads the same user `brew.env` Homebrew reads.** Homebrew loads `/etc/homebrew/brew.env` and `<prefix>/etc/homebrew/brew.env` before it chooses the user file, and a `HOMEBREW_XDG_CONFIG_HOME` line in either of those files can move that file when `XDG_CONFIG_HOME` is unset. Tankard previously ignored that redirect, so a `SUDO_ASKPASS` helper in the redirected file could be missed. Detection and the sudo preflights now follow Homebrew's order on both Apple silicon (`/opt/homebrew`) and Intel (`/usr/local`).

## [0.9.15] - 2026-12-20

**Requires Homebrew 7.0.13 or newer.** Uninstall now previews removals with `brew uninstall --dry-run`.

### Upgrades & Auto-Update
- Auto-update now respects skip-this-version and bump rules across the full dependency and installed-dependent graph, and checks new-version dependencies before running in bottles-only mode.
- **Upgrade N Selected** now names skipped or self-updating packages that Upgrade All leaves out, warns in the plan sheet, and requires explicit confirmation before upgrading them (including on Resume/Retry).
- Re-validating a stale remote upgrade plan on **Confirm** now re-splits the plan cleanly before running.
- Hand-picked interrupted-run journals without package IDs no longer offer an ambiguous fallback upgrade.
- Upgrading a package whose name starts with a digit (like `7zip` or `1password`) is now parsed accurately in upgrade results.
- Formulae installed without a bottle are now labeled "Installed without a bottle" / "Unbottled" (and HEAD installs "Installed from HEAD") instead of "Built from source".

### Restore Points & Rollback Safety
- Rollback uninstalls now fail closed using kernel file-identity (`stat`/`lstat`) checks to ensure the kept keg, target keg, and `opt` symlink still match the confirmed plan before running `brew uninstall`.
- A failed reinstall during a restore now cancels subsequent rollback steps and reports which steps were skipped.
- **Stop After Current** during a restore now lets an in-progress rollback chain finish its link/pin steps instead of leaving a formula unlinked.
- Changing or modifying restore points automatically closes any stale restore confirmation sheet, and demo mode now supports `brew link` during rollbacks.

### Uninstall, Services & Brewfile
- Uninstall now previews with `brew uninstall --dry-run` and asks for confirmation whenever Homebrew would remove extra packages (for example via `brew.env` autoremove); restore rollbacks skip uninstalling when extra removals would occur.
- Registered `brew services` listed as `none` now offer **Stop** (unregistering their launch plist), and a refused `brew services stop`/`restart` that prints a warning while exiting 0 is now recorded as failed with Retry.
- Canceling a Brewfile export while it is counting packages no longer overwrites the existing Brewfile on disk.

### UI, Notifications & Reliability
- Clicking an older upgrade-results notification no longer opens or interferes with a newer in-progress run.
- Discover and Adopt recover cleanly from a damaged catalog cache instead of getting stuck.
- Vulnerability-scan consent text now names the exact source repository URL and version tag.
- History and Auto-update logs are preserved on read failures instead of being overwritten, Clean Up previews track `HOMEBREW_CACHE` and cleanup age, and `sudo -k` runs after password-authenticated Quit Anyway installs.

## [0.9.14] - 2026-12-15

### Highlights
- Skipped versions stay skipped. Skip Version on a self-updating app is no longer forgotten when "Include self-updating apps" is off, or a check of those apps fails.
- Unpin and Pin work in one click. The screen no longer shows the old state.
- A failed save can't cost you a restore point. Old restore points are deleted only after the new one is safely saved, and only Tankard's own restore-point files are touched.
- Exporting a Brewfile can't lose the one you already have. Tankard writes the new file first, keeps a backup of the old one, and only then swaps them.
- Remove Unused Dependencies checks the list again right before it removes anything, so a package that became unused after you opened the sheet is never removed unseen.
- Reverting to standard Homebrew no longer overwrites your first shell-profile backup.
- Passwords and tokens in URLs stay out of Tankard's files. History keeps https://•••@host/… and the same masking covers status.json, upgrade.log, the Auto-update log and its notifications. Files saved by an earlier version are cleaned the next time Tankard writes them.

### Fixed
- **Remove Unused Dependencies now checks the list again right before it removes anything.** Before, a package that became unused after you opened the sheet was removed too. If the list is different at that moment, nothing is removed: the sheet shows the new list and asks you to click Remove again.
- **The uninstall confirmation for an app no longer promises more than brew does.** It said your settings and data for the app stay on this Mac; a few apps' own uninstall steps delete some of their files (Microsoft Teams removes its preferences file, for example). It now says they usually stay.
- **Reverting to standard Homebrew no longer overwrites an earlier shell-profile backup.** Running the Revert script a second time (for example after `brew update` failed the first time) copied the already-edited profile over the backup of your original. Each run now makes a new backup (`<profile>.tankard-backup-<date>`, with `-2`, `-3` added if the name is taken) and stops before editing the profile if a backup can't be made.
- **Exporting a Brewfile can no longer lose or half-write the one you already have.** Before, "Replace" in the save panel let brew overwrite your Brewfile directly, so a write that failed or was stopped halfway left you with neither the old nor the new file. Now brew writes a temporary file next to it and Tankard swaps the finished file in with one rename; if the export fails, times out or is cancelled, your Brewfile is untouched and the temporary file is deleted. When it replaces a Brewfile, Tankard first keeps a copy beside it (`Brewfile.tankard-backup-<date>`, with `-2`, `-3` added if that name exists; it never replaces an earlier backup), and refuses to export if that copy can't be made or the Brewfile changed in the meantime. A Brewfile that is a symlink is written through: the link stays and the file it points to is replaced (and backed up).
- **Unpin (and Pin) now shows the new state after one click.** A status read already running no longer brings back the old pin.
- **A failed save can no longer cost you a restore point.** Before, if writing a new restore point failed, Tankard could still delete your oldest saved one. Now it deletes old restore points only after the new one is safely on disk, picks them from the files actually saved (newest 20 kept, ties broken the same way every time), and deletes only its own restore-point files: never a folder, a link, a renamed or copied file, or anything outside the restore-points folder.
- **Passwords and tokens in URLs no longer end up in Tankard's files.** Adding a tap from a URL with a user name and token kept the URL as typed in History; now History keeps `https://•••@host/…` (brew still gets the real URL, and Retry isn't offered for it). The same masking now covers the Homebrew git remotes in `status.json` and `tankard status`, `upgrade.log` (including what an install prints after Quit Anyway), the Auto-update log and its notifications, and the saved "Last refresh failed" message, and it also hides token parameters such as `?access_token=`, `Authorization:` headers, `-u user:password` and GitHub tokens. History, the Auto-update log, the status cache and the insights cache saved by an earlier version are masked when this version reads them and cleaned on disk the next time each is saved.
- Skip Version is kept when Include self-updating apps is turned off or Homebrew's check of those apps fails. It is cleared only by a newer version or an upgrade.

### For contributors
- Release scripts fail closed: a failed or empty temp dir, a failed git status, a phase without its completion line, or a pre-push hook that isn't executable now fail the gate (#86).
- Fixed: a release self-test's cleanup could delete the developer's checkout when its own safety guard refused (guard now runs before the cleanup is armed) (#86).
- Release workflow: candidate builds (signed, notarized, no tag) via workflow_dispatch (#87).

## [0.9.13] - 2026-12-10

### Fixed
- **Karabiner-Elements is now held instead of upgraded, because Tankard can't tell whether it is running.** 0.9.12 upgraded it while it was open, which is what the keyboard-app safeguard was meant to prevent. Karabiner-Elements installs from a package, so Tankard has no app file or quit ID to look for, and brew's own quit step was turned off for it. Tankard now holds the upgrade (the step shows as skipped, not failed) and says what to do: quit Karabiner-Elements, then run `brew upgrade --cask karabiner-elements` in Terminal. The same rule covers every keyboard app on the list (dictation, launcher, shortcut and key-remapping apps): if Tankard can't confirm the app is closed, because it has no app file or no ID to know it by, or a part of it is running, the upgrade is held instead of run. Automatic updates leave such an app out too. An app Tankard can confirm is closed, or can quit itself, upgrades as before.

## [0.9.12] - 2026-12-10

### Changed
- **The "Full log saved to ..." line on the upgrade sheet and the progress panel is now a link.** Click it to open the log in its default app. Right-click for Show in Finder, Open Log and Copy Path (the full path). If the log file is gone, Open and Show in Finder are dimmed and the tooltip says so; Copy Path still works. Demo mode, which writes no log, is unchanged.

### Fixed
- **Tankard now quits an app that watches your keyboard before upgrading it, and no longer reopens it.** This covers dictation, launcher, shortcut and key-remapping apps such as Wispr Flow, Superwhisper, Karabiner-Elements, Hammerspoon, BetterTouchTool, Keyboard Maestro, Raycast, Alfred, TextExpander, Espanso and Homerow. In 0.9.11, Homebrew replaced Wispr Flow while it was open; macOS then asked for Accessibility access again while the old copy was still watching the keyboard, and one Mac's keyboard became unusable. Now the plan page names the app, Tankard asks it to quit (the way the Quit menu item does, never by force) and waits up to 15 seconds, and only then upgrades it. If the app doesn't quit, or Tankard can't tell which app to close, that app's upgrade is held and the sheet says so. After the upgrade the app stays closed, and the sheet says so, also after a failed upgrade or a Stop. macOS may ask you to allow the app again in Privacy & Security. With "Don't quit running apps during upgrades" on, an open app of this kind is held instead of quit, and automatic updates leave it alone while it is open. Tankard finds the open app by the bundle ID in the installed app, not by the cask name alone. The list of apps is built into Tankard; an app not on it upgrades as before.
- **Quit rules that end in `*` now find the running app.** A cask's quit ID such as `com.electron.wispr-flow*` matched nothing before, so Tankard did not know the app was open. It now matches that ID and IDs under it (`com.electron.wispr-flow.helper`), but not an unrelated ID that only starts the same way. This is narrower than Homebrew's own matching on purpose.
- **After Tankard updates itself during a run, it now holds every remaining app (cask) update until you relaunch it, so an app can't be left half-removed.**
- **Restoring a restore point after Tankard updated itself now waits for a relaunch, like other updates.**
- **In a group of apps that need your password, an app whose name starts with a digit (1Password, for example) now shows as upgrading when brew reaches it.** Before, its row stayed waiting, and Stop Now reported it as not run instead of stopped.
- **Automatic updates no longer upgrade a connection app while someone is connected.** An unattended run (0.9.12) now leaves Tailscale, AnyDesk, Parsec, the VPN and remote-desktop apps that stop a service, RustDesk and the apps you added under Settings ▸ Upgrades out of the run while anyone is connected to this Mac over SSH or Screen Sharing, a plain SSH login included, or while that can't be checked. The log and the run say "a remote session is connected", or "couldn't check for remote sessions" when the check itself failed; the app is tried again at the next run. Before, such an app that wasn't running (or any of the first kind with "Don't quit running apps" on) could be upgraded overnight while you were connected from elsewhere, and cut you off. Formulae and other apps still upgrade.
- **An SSH login no longer makes Tankard think you are away from this Mac.** Remote-safe upgrades (Tailscale and other connection apps left out of Upgrade All) now apply when someone is using this Mac's screen over Screen Sharing, not whenever any SSH session is open. A plain SSH login, such as an automation agent connected over your tailnet, is ignored while Tankard runs in your own desktop session, unless a Screen Sharing viewer is tunnelled through it. When Tankard cannot tell (another user at the screen, no desktop session), it keeps the remote-safe behavior.
- **When several apps need your password, Tankard now checks again right before asking, as it already did for a single app.** If something changed since you pressed Upgrade, those apps don't run and the sheet says why, with the command to run in Terminal. The group also waits for another Homebrew command to finish instead of failing at once.
- **When an upgrade waits for Homebrew to finish another task, Tankard checks again before asking for your password.** This covers single apps, groups of apps and restores; if something changed while it waited, the step doesn't run and the sheet says why.

## [0.9.11] - 2026-12-08

### Fixed
- **Opening Tankard from the menu-bar icon should no longer leave the menu bar unresponsive until you switch apps.** We couldn't reproduce this on macOS 26 or 15; if you saw it on macOS 27, please let us know whether it's fixed.
- **Upgrading Tankard together with an app that needs your password no longer skips that app's password dialog.** Tankard's own cask now always runs last in Upgrade All, a multi-select upgrade and Retry Failed, after every step that asks for your password. Before, Homebrew could replace Tankard first; macOS then no longer vouched for the running copy, its password dialog correctly refused to open, and the sheet wrongly said the dialog "was cancelled". If Tankard is replaced during a run anyway (by Homebrew in Terminal, for example), the steps that need your password wait instead of failing, and the sheet says so and offers Relaunch Tankard. A refused password request is no longer reported as a cancel. After Tankard upgrades itself, the finished sheet offers Relaunch Tankard: the new version isn't running until then, and the sheet names the steps that still need your password, to upgrade again after the relaunch. Text that a formula or cask prints can no longer make Tankard report a refused or replaced password dialog, and Relaunch Tankard opens the app only if it is signed by the same developer as the running copy; otherwise Tankard asks you to reopen it yourself.
- **Upgrade no longer opens an "Upgrade 0 packages?" sheet when you are connected remotely and every upgrade is a connection app.** When Upgrade All leaves out everything (Tailscale alone, for example), the sheet is now titled "Nothing to upgrade from here", names what was left out, and says how: at this Mac Tankard upgrades them as usual, and from here a single-package upgrade works for the apps that can run with `--no-quit` (it may drop your connection for a moment, so do it when you can reconnect); the others (ZeroTier, NordVPN and the like) wait for this Mac. It has one OK button. The old note's "Upgrade each one on its own" was wrong for those apps. The toolbar count still counts every outdated package.
- **Upgrade checks again who is connected when you press it.** Before, the plan was split once, when the sheet opened, so if someone connected to your Mac (SSH or Screen Sharing from another machine) while the sheet was open, Upgrade could still upgrade an app that connection runs on. If the connection changed the plan, the sheet now shows the new plan and nothing runs until you press Upgrade again; a session that ended is picked up the same way. Apps waiting for "Upgrade when at this Mac" are offered only when you come back to Tankard at the Mac, and always ask before anything runs.
- **The macOS-support and pkgconf messages are now translated.** The notes for an update that no longer supports macOS or needs Linux, its Pin hint, the Upgrade menu item, the automatic-update skip reasons, and the line saying pkgconf stays built from source were shown in English in German, French, Spanish, Japanese, Chinese, Portuguese, Italian and Korean.
- **Tankard no longer swaps pkgconf for a bottle built for another macOS version.** Homebrew rebuilds pkgconf from source after every upgrade when its bottle was built for a different macOS major than the running one, so the swap only started a loop. Homebrew keeps pkgconf built for this macOS; Tankard offers no replacement for it.

## [0.9.10] - 2026-12-04

### Added
- **Remote-safe upgrades.** When someone is connected to your Mac over SSH or Screen Sharing (a Tailscale address is noted), Tankard changes how it upgrades the apps your connection may run on. Tailscale, AnyDesk and Parsec are asked for their password first, while you are still connected: brew's `--no-quit` is used, only when Tankard runs in your own desktop session. The app still restarts briefly afterward, so your session may drop for a moment and reconnect. Upgrade All leaves these apps out and says so; an app whose upgrade stops its service (ZeroTier, NordVPN, Mullvad, ProtonVPN, TeamViewer, Splashtop, Jump Desktop Connect, Chrome Remote Desktop Host, RustDesk) is offered only "Upgrade when at this Mac": when you next bring Tankard forward at this Mac, its plan opens and asks first, and nothing runs until you confirm. Settings ▸ Upgrades has a list for more apps (treated like the second kind).
- **Tankard reopens a connection app an upgrade left closed.** After an upgrade run, if Tailscale or another listed app that was open is not running within about 15 seconds (a cancelled or timed-out password dialog after brew quit it, for example), Tankard opens it again and says so in the finished sheet. If that fails, the sheet names the app and what to do.

### Fixed
- **Intel Macs whose CPU can't run Intelbrew bottles are now offered standard Homebrew, with the reason.**

## [0.9.9] - 2026-12-02

0.9.8 was tagged but never released; its changes ship here.

### Changed
- **The log records successful background updates.** Each background `brew update` that works now leaves a line in the log with its start time and how long it took, not only the failures.
- **A sheet a background refresh opened no longer pulls Tankard forward.** The offer to finish an interrupted upgrade, which appears after the launch read, takes no focus from the app you are using. Sheets you open yourself behave as before.
- **Tankard checks App Management only when a cask action needs it.** The check no longer runs when Tankard opens (it could bring up a macOS notice unprompted). It runs right before an install, upgrade or uninstall of an app, as it did before for the first use of the gate.
- **An update that needs Linux says so.** When the new version of a formula needs Linux (hcxtools 8.1.0), Tankard shows "This update no longer supports macOS" with the Pin action instead of offering an upgrade that fails, and leaves it out of Upgrade All. If such an upgrade fails anyway, the run sheet gives the same explanation instead of a plain build failure.
- **Updates that need Linux stay out of everything that queues an upgrade.** Background auto-update skips them (the log says the new version no longer supports macOS) and also skips an app whose dependency needs Linux, so a failing `brew upgrade` is not retried every cycle. The upgrade counts and Upgrade vulnerable packages leave them out too. A Linux requirement that applies only to building, testing or an optional feature no longer counts.

### Fixed
- **Updating from 0.9.7 no longer shows a Linux-only update as ready.** The saved package list from 0.9.7 did not know which updates need Linux, so for up to an hour after the update Tankard could offer one and Upgrade All would run it. Tankard now ignores that old list and reads Homebrew again.
- **The Linux-only message is fully visible.** The detail pane no longer cuts it off before the Pin advice.
- **A Linux-only update is described as one.** It no longer says it will compile from source, the pinned panel keeps the Linux reason instead of "Unpin it to upgrade", and Copy Upgrade Command is off for it.
- **The "not included" count matches the Upgrades tab.** It now counts updates that need Linux.
- **No Retry after a Linux-only failure.** Retrying an update the Mac can't install only failed again.
- **Stop Now no longer hides behind the password dialog.** While the password dialog is open, Stop Now closes it at once without the "Stop now?" question, which used to sit under the dialog where you could not answer it. A question already open when the dialog appears is withdrawn.
- **The password helper's log names the real source of a cancel.** A cancel mark that did not come from Stop Now was logged as "Stop Now"; the log now says what actually cancelled the dialog.

## [0.9.7] - 2026-12-01

### Added
- **One password for a group of apps.** During Upgrade All, apps that need your administrator password are now upgraded as a group with a single password dialog, after the other upgrades, instead of one dialog per app. It is on by default. **Ask for my password once for apps that need it** in Settings turns it off, and then each app asks separately as before.
- **Stop Now stops at safe points.** Stop Now no longer cuts an install off mid-step: it waits for the next safe point, and the sheet says it is holding. Quit Anyway, in the quit dialog, quits while a held install keeps running. When you open Tankard while Homebrew is busy, you can browse straight away and Tankard says why upgrades wait.

### Changed
- **A password group can't be stopped partway.** Once the group's password dialog has been answered and the group has started, Stop Now lets it finish, and Tankard then checks each app. Within a group, a later app may continue without asking again if macOS still has your password cached.
- **Settings: the theme preview draws a sidebar.** The Appearance preview shows a small sidebar instead of an empty strip.
- **The password dialog closes when you lock the screen.** If the screen locks, the Mac sleeps or you log out while a password dialog is open, the dialog cancels itself, and the step is recorded as cancelled rather than failed.
- **Release checks (for maintainers): `Scripts/release.sh` no longer launch-checks on a host Mac.** `Scripts/launch-check.sh` now runs the app in a throwaway home seeded with copies of Tankard's folders, and never writes to the real ones. It still uses the live preferences and the real Homebrew, so it refuses to run outside GitHub Actions (`GITHUB_ACTIONS=true` and `CI=true`) or a virtual machine. On a host Mac, run `release.sh --skip-launch-check` and launch-check the app in a VM, or let the release workflow do it. Nothing changes for users of the app.

### Fixed
- **Tankard opens without waiting on Homebrew.** The check for a running Homebrew at launch no longer holds up the window.
- **Stop Now closes the password dialog.** Pressing Stop Now while Tankard's password dialog is showing now dismisses it. In a password group, the apps after it are recorded as stopped or not run, not as failed.
- **History shows what really happened.** When a stop was held while brew ran on to its own end, History records brew's real result (succeeded or failed) instead of "stopped". A password group's entry lists each app's outcome.

## [0.9.6] - 2026-11-30

### Changed
- **The password dialog says how many to expect.** During Upgrade All, when several apps need your administrator password, each dialog now says which one it is, for example "To upgrade windows-app (about 2 of 4 that need your password)". The plan notes that each of these asks separately. A single password step looks as before.
- **Settings: a wider two-column window.** General, Upgrades and Appearance share one 760 pt layout: related options sit side by side instead of in a tall single column. Appearance shows a live preview of the selected theme beside the theme list.

## [0.9.5] - 2026-11-30

### Fixed
- **An app that updated itself no longer stays in Upgrades.** A cask whose app had already updated itself (Brave, Shottr) could stay listed after Upgrade All, although `brew upgrade` had nothing to do. Tankard compared Homebrew's record of the version it installed, which the app's own updater doesn't change, with the tap's version. It now also reads the app's own version from `brew info`, and adds such an upgrade only when the app itself is clearly older. When Homebrew gives no app version, or one that can't be compared, Tankard goes by Homebrew's own answer.
- **The Installed version shows what the app is now.** When a self-updating app has moved on from Homebrew's record, the list and the detail pane show both, for example "1.100.59 (Homebrew record: 1.99.56.0)".
- **An upgrade brew didn't do no longer says "Upgrade complete".** When brew prints "Not upgrading …, no newer app version was detected" and exits successfully, the sheet says "Already up to date (app updated itself)", doesn't count the package as upgraded, and History records no change.
- **The Upgrade button shows only in Installed.** Discover and Services also had the status bar's Upgrade button, which in Discover read as an action on the package in the detail pane, where the button is Install. The button and the pinned-upgrades note beside it now show only in Installed. The rest of the status bar is unchanged, as are Homebrew > Upgrade All and the menu-bar icon.
- **App Management is checked again after the welcome sheet.** If you allowed it and clicked Done without **Check**, Tankard could still show "Allow Tankard to update apps" before your first app install; **Relaunch Tankard** could also skip that sheet when the permission wasn't in effect. Tankard now repeats the check at later launches and at the first-use permission check when an installed Homebrew app is available. Retries and actions that bypass that permission check skip the probe. When the probe gives a clear answer, Tankard uses it to decide whether to show the permission sheet. The welcome sheet doesn't come back, and now says that some installs and upgrades may still ask for your administrator password.

## [0.9.4] - 2026-11-29

### Added
- **Upgrade only the packages you pick.** In Installed, ⌘-click (or ⇧-click) to select several packages; the status bar's Upgrade button then reads "Upgrade 3 Selected" and upgrades only those, through the same plan and confirmation as before. Rows without an upgrade and pinned ones don't count. With nothing upgradable selected the button upgrades everything, as before. Right-clicking the selection offers the same, and Homebrew ▸ Upgrade (⌘U) follows the selection. Esc clears the selection. The detail pane shows the last package you clicked.
- **The upgrade sheet shows the download speed and time left.** While brew downloads, the status line adds how fast the data arrives and, once the speed is steady and the size is known, about how long is left: "Downloading 10 of 11 · 2.1 of 2.3 GB (91%) · 4.2 MB/s · about 50 sec left". The speed is an average over the last few seconds, so it follows a slow-down. When no new data has arrived for about 5 seconds, the line says "Waiting for data…" instead, so a stalled download no longer looks like a slow one. VoiceOver reads the line as a sentence ("4.2 megabytes per second") without announcing every change.

### Changed
- **No Upgrade button in the detail pane.** Select a package and use the status bar's "Upgrade 1 Selected", its right-click menu or ⌘U. The pane still shows the upgrade command and Skip Version.

### Fixed
- **Esc closes the bottle banner.** When the window shows "A bottle is available", Esc dismisses the banner, unless a sheet, alert, popover or a text field is in front.
- **VoiceOver announces the bottle banner when it appears.** It is read once when the banner shows, and again when another formula is added to it.
- **A failed scheduled check no longer clears a Refresh error.** If a quiet background check can't reach `brew update`, the window keeps the earlier Refresh error banner and the saved failure, instead of dropping them.
- **Upgrade stays off while Auto-update is running.** When Auto-update is holding the queue, the window and menu-bar Upgrade actions stay disabled, and an open upgrade plan is left as it is.
- **A lock-wait timeout says Homebrew is locked.** If another Homebrew command keeps brew's lock until the wait runs out, Tankard reports that it's locked and to retry once that command has finished, instead of a generic failure.
- **Vulnerability counts follow what's installed now.** The scan summary and the menu-bar new-vulnerabilities notice drop packages you've already upgraded or uninstalled, instead of keeping the count from when the scan ended.
- **Stop Now stops everything.** Pressing Stop Now while a download or package was running could let a short package waiting behind it (such as an upgrade) start and finish anyway, because the waiting ones were cancelled one at a time. Stop Now now cancels the running command and everything waiting in one step, so nothing starts after it. Stop After Current skips the downloads and packages still waiting in one step too.
- **Clean Up reads the list again after an upgrade outside Tankard.** If Homebrew upgraded something outside Tankard (for example in Terminal) after Tankard's list was read, even while that read was still running, Clean Up could run with the old list and remove a previous version that "Keep the previous version after upgrades" keeps. When Homebrew's folders changed after the list was read, Clean Up now reads the list again first and shows the preview made from it. The kept list also follows the same `brew.env` the cleanup command runs with when a shell profile's `XDG_CONFIG_HOME` changed since launch.
- **Clean Up removes only what its preview lists.** `brew cleanup` also uninstalls formulae nothing needs anymore (autoremove), which the Clean Up sheet never listed, so Clean Up could uninstall software without showing it, such as a dependency left behind after an Uninstall. Clean Up now runs with `HOMEBREW_NO_AUTOREMOVE=1`, for the preview and the real run, and stays off, with the reason in the sheet, whenever a `brew.env` file could turn autoremove back on or can't be read. The sheet no longer offers a command to copy. Remove Unused Dependencies is the place to remove unneeded formulae.
- **Upgrade names a selected package the list is hiding.** A single selected package stays selected when a search hides its row (changing the filter clears it), and the status bar still read "Upgrade 1 Selected". The button, its tooltip and VoiceOver name, Homebrew > Upgrade and the upgrade plan now name it, as in "Upgrade wget (hidden by filter)". Several hidden packages are listed by name, up to three, then "and N more". What the click upgrades is unchanged.

## [0.9.3] - 2026-11-24

### Fixed
- **VoiceOver reads the bottle notice clearly.** In the window's "A bottle is available" banner, the box icon is no longer read, and Show and Replace with Bottle say what they do ("Shows the Bottle available list"). In the menu-bar menu, the bottle and new-vulnerabilities notices are read as their sentence followed by where they go, instead of an icon name and a trailing "Show". The menu-bar menu's scan line, above them, is read as the scan result it shows ("Scanned 11 · 2 vulnerable") followed by where it goes, not only as "Show vulnerable packages in Tankard".
- **Fewer stray words for VoiceOver in the menu bar and main window.** The menu-bar menu's rows (Upgrade All, Check Now, Open Tankard, Quit Tankard) and its Auto-update line no longer read their icons. In the main window, the Available column reads "Upgrade available: 2.1" instead of an arrow's name, the spinner shown during a refresh says what is happening, and the status bar no longer reads its "·" separators. The size total in the summary strip above the list is read as "289 MB on disk" (or "measuring…") without its leading "·".
- **Settings ▸ Upgrades shows the last scan in your language.** The line under Scan Now began with "Vulnerabilities:" in English in every language.

## [0.9.2] - 2026-11-23

### Added
- **Tankard says when a source build gets a bottle.** When a formula you built from source has a bottle after `brew update` (Refresh, Check Now, a background check or Auto-update), a banner at the top of the window says "A bottle is available for vim", with Show, Replace with Bottle and a close button; the menu-bar menu and the status bar's note after a Refresh say the same. With "Notify me about new upgrades" on, a notification follows the same rules as new upgrades: none while the window is in front for a Refresh, and none on the first check after turning it on. A click opens Installed ▸ Bottle available. Each formula and version is announced once, and Tankard never replaces a formula by itself: only your click on Replace with Bottle does.

### Fixed
- **Stop After Current no longer stops the next package.** When the next package had just started but the window hadn't shown it yet (for example while the "Quit anyway?" question was open), Stop After Current interrupted it like Stop Now, without asking. A package brew has started now always finishes; only the ones still waiting are skipped.
- **One package-list read at a time.** When a background `brew update` and a scheduled check both finished during a read, each started its own read afterwards and the two ran at once. The first to end cleared the "Refreshing" state while the other was still reading, so a later refresh could start a third read and Auto-update could treat Tankard as idle. They now read one after the other.
- **A cancelled password dialog is always noted.** If brew started a package before Tankard had finished opening the run (more likely on a busy Mac), cancelling the administrator password dialog during that package could leave a plain ✓ instead of the note that brew skipped the part needing sudo (such as a background service it couldn't remove). The run is now fully set up before any package starts.

## [0.9.1] - 2026-11-22

### Highlights
- **Replace's result notes stay in the sheet.** The recovery command, kept-copy location, "Stop came too late" and "may be incomplete" used to appear only as orange log lines that could be cut off at the sheet's width. The log still keeps them; the sheet now shows them wrapped and selectable under the result headline, with Copy when a note contains a command.
- **Copy copies only Replace's recovery command.** The app name and brew command shared a sentence, so Copy included the backtick spans. The command now has its own field and Copy pastes it. Other notes are literal, so a backtick in a path isn't treated as a command; the localized sentence is unchanged.

### Fixed
- **The menu-bar check time stays current.** It could say "Checked just now" long after the window showed an older check. The menu now updates its relative time while it is open, so it stays in step with the window.
- **A killed test process still gets the two-pass defaults sweep.** The sweeper used a name list based on the process ID and reread it after the owner exited. If a new test process reused that ID, its suite names could be swept too. The list now includes a token chosen when the sweeper is armed, and the sweeper gets that exact path. After the owner exits, it copies the names written so far and both passes delete only those names.
- **VoiceOver identifies the plan's package icons.** The cask and formula icons were read as "Window" and "Box"; they are now labeled "Cask" and "Formula".
- **The upgrade header includes upgrades left out of Upgrade All.** When every listed upgrade was pinned or held, the header said everything was up to date even though the Upgrades filter still showed them. It now says how many aren't included.
- **Self-updating casks show tap versions that Homebrew can upgrade to.** A newer version could appear in Available without an upgrade arrow or count when `brew outdated` omitted the cask. Tankard now compares installed and tap versions, keeps those upgrades visible and counted, and still leaves them out of Upgrade All unless requested.
- **Auto-update leaves self-updating casks to their own updater.** A scheduled or background Auto-update could upgrade a self-updating cask that was left to the app's own updater, even with "Don't quit running apps" on. This is the default when "Include self-updating apps" is off. It affected casks `brew outdated` lists by default, and the upgrades above that are now kept visible. Auto-update now skips those casks and logs "set to update itself". Casks you set to "Homebrew updates it" still upgrade.
- **Long command paths wrap at path separators.** Fetch commands used to break inside paths such as `homebrew/core/libffi`. They now wrap at slashes, using invisible break points after each `/`. Copy and the tooltip keep the original command; the command text itself isn't selectable, so those break points don't end up on the pasteboard.

## [0.9.0] - 2026-11-20

### Highlights
- Check Brewfile… runs exactly the file it showed you, and warns when that file loads other files
- Replace with Homebrew's Version checks its safety copy before brew runs, and keeps copies where cleaner apps don't empty them
- A brew error after the app was already replaced is a warning, not a failure

### Changed
- **Replace keeps its safety copies in Application Support.** A copy kept after a run is now in ~/Library/Application Support/net.mindtricks.tankard/replace-backup/ instead of ~/Library/Caches, which cleaner apps empty. Copies 0.8.10 left in Caches are still listed at launch, in the same notice; Tankard doesn't move or delete them.
- **Replace checks the safety copy before brew runs.** The copy must be the whole app: every file, folder and link in the same place, files the same size, links pointing to the same place, the same bundle ID and versions, and, when the app's signature verifies, a copy whose signature verifies too. If it isn't, Tankard deletes the copy, says "Tankard couldn't make a reliable safety copy of <App>, so it didn't replace it.", and brew doesn't run. An app with more than 200,000 files and folders isn't compared, and isn't replaced.

### Fixed
- **A brew error after the app was replaced is a warning.** When brew reports an error but the app is already a whole app of the cask's version whose code signature checks out, the result sheet now says "Replace finished with a warning", counts the app as replaced with an orange mark, and no longer says "Replace finished with problems", that Homebrew is busy, or to retry. If the new app's signature doesn't verify, the run is a failure and the sheet says the app may be incomplete and where the copy of the old version is. The signature is checked in the background; the sheet says "Checking the new app…" meanwhile.
- **Stop Now after brew had already replaced the app** now says "Stop came too late: <App> was updated to <version>", with where the copy of the old version is, instead of reporting a stopped run.
- **After Stop Now puts the old app back, the sheet says how to clear brew's record**: copy the app aside, run `brew uninstall --cask --force <cask>` with the cask's full name (quoted for the shell), then put the app back. Tankard doesn't run that command. This was 0.8.10's known issue; the steps are the same.
- **A safety copy on another volume keeps the app's links.** When Application Support and the app are on different volumes, the plain copy followed the links inside the app (a framework's Versions/Current), so it was not the same app as the original.

### Security
- **Check Brewfile… runs exactly the file it showed.** Tankard reads the Brewfile once and gives brew a private copy of those bytes (in a folder only you can read, deleted when brew is done), so the file can't be swapped between the preview and the check. It refuses, each with its own message, a symbolic link ("Choose the file it points to instead"), a folder, a named pipe, a device, a file over 1 MB and a file that isn't UTF-8 text. When a check times out, the private copy is deleted only after brew has stopped.
- **A Brewfile that loads other files gets a warning.** When the file uses `require`, `require_relative`, `load`, `__dir__` or `__FILE__` (outside comments, and not as a method of some other object like `obj.load`), the preview and the confirmation say: "This Brewfile loads other files. Tankard runs a private copy, so files it loads by a path relative to the Brewfile won't be found." The check still runs.
- The new messages are translated into all of Tankard's languages, and the German Brewfile messages now use "das Brewfile" throughout.

### Known issues
- **A Brewfile that loads a file next to it doesn't find it.** Because brew runs a private copy, `require_relative "other"` or a path built from `__dir__` looks in the private copy's folder, not the Brewfile's. Tankard warns about this (see above); a file loaded by its full path is found.
- **Stop Now during Replace** can still leave brew listing the cask as installed while the old app is back; the result sheet gives the recovery steps (see above).

## [0.8.10]

### Added
- **Replace with Homebrew's Version.** Homebrew can only adopt an app when it is exactly the version the cask installs, so an older copy you installed yourself stayed under "Needs update first". When the cask's version is newer, the app's row now has **Replace with Homebrew's Version…**: a plan shows the app, its version and the new one, and that your settings and data in ~/Library are not touched; from then on Homebrew manages the app. The app has to be closed first (Tankard asks, it doesn't quit it). Tankard keeps a copy of the app while brew runs. The copy is deleted only when brew finished, the app is a whole app (a real Info.plist and a real program inside it, not a link), and that app is the cask's version. Otherwise the copy is kept. If brew fails and the app is gone or only partly there, what brew left is moved aside and the copy is put back. If the app updated itself or was opened again in the meantime, Tankard doesn't start. If Homebrew is busy, Tankard does not wait. Homebrew can wait up to 180 seconds on its download lock and then install from its cache, and still report an error: Tankard then says the app was updated to that version and keeps the copy of the old one, and does not say Homebrew is busy. When brew stops without changing the app, Tankard says to try again in a moment and keeps the copy. If Tankard quits while brew is still running, the next launch does not move the copy: one notice says "Tankard kept a safety copy of <App> from <date>." with Show in Finder. A `<App>.app.partial` in that folder is what Homebrew left behind, not a safety copy: the notice names it as what Homebrew left of the app, still with Show in Finder, and never moves or deletes it. Never offered for an older or equal version, for a cask version that is a build number and is not newer than the app's (2.0 with build 200, against 199), for a cask that installs more than one app or anything besides the app, or when only the app's name matches. A dotted newer version is offered, including 2 against 2.1, even when the app's build number is a different sequence.

### Fixed
- **No more Security warnings at launch.** Tankard and its password dialog checked their own code signature on the main thread, and macOS logged "This method should not be called on the main thread as it may lead to UI unresponsiveness" about 12 times each time Tankard started, and again each time the password dialog opened. The checks now run on a background thread; what they decide is unchanged.
- **The French Upgrades settings are as tall as the other languages.** "Mise à niveau auto :" fits next to its pop-up again, instead of pushing it onto a line of its own.
- **VoiceOver follows Tab to the View picker on macOS 26.** With the keyboard focus on the toolbar's Installed / Discover / Services control, macOS 26 didn't report it as focused. It now does, as on macOS 15.

### Known issue
- **Stop Now during Replace.** Stop Now while brew is removing the app can leave brew listing the cask as installed while the old app is back. Scanning again still treats it as already from Homebrew, so Replace is not offered. To clear brew's record, first copy the app somewhere safe (or quit it and drag it to the Desktop), because `brew uninstall --cask --force <token>` deletes the app at the cask's path as well; then run it and put the app back.

## [0.8.9]

### Fixed
- **Cancelling the password dialog while "Quit anyway?" is open is recorded.** With the quit question up (the Dock's Quit, AppleScript's `quit` or a logout during a run), the run's sheet stopped moving until the question was answered, and a password dialog cancelled meanwhile left that step with a plain ✓. The question no longer holds up the sheet, and the step says brew skipped the part that needed the password.
- **Upgrading Tankard with Homebrew says what happens.** The plan said Tankard would be "closed during the upgrade and opened again afterwards"; it stays open while Homebrew replaces it, then offers to relaunch, and now says so.
- **VoiceOver.** The "Select a package" picture is no longer read as "Box", and Settings' pop-ups and time field are read once ("Check every", not "Check every, Check every").
- **"Quit anyway?" follows the run.** The question kept the step it opened on ("still upgrading lz4 (9 of 17)") after the run had moved on or finished. It now shows the step that is running, and when the run finishes while it is open it closes and asks "Homebrew has finished. Quit Tankard?" instead.
- **Arrow keys move the segmented filters on macOS 26.** With the filter (All / Upgrades) or another of Tankard's segmented controls focused, ← and → did nothing on macOS 26.
- **VoiceOver follows Tab to the segmented controls on macOS 26.** The focused element was an unnamed group or button, so VoiceOver stayed where it was. Each control is now one element, "Filter, All 66", that VoiceOver lands on; pressing it moves to the next option, and each option is in its actions.
- **The upgrade plan takes the first click.** Shown while Tankard wasn't the active app (from the menu bar with the Dock icon hidden), the plan's buttons only woke the window on the first click. The plan's window now takes the click, and Tankard brings the plan to the front when it appears.
- **A Brewfile with `tap "homebrew/cask"` can be installed with Tankard.** Restore greyed out Install with Tankard until that tap was added, which Homebrew no longer needs (and refuses without --force). homebrew/core and homebrew/cask now show "Built into Homebrew" and don't hold it up.
- **Focus rings with Full Keyboard Access.** The rings on the plan's password "Details", the Details pane's dependency links and its dependency tree sat beside what they marked; they now surround it.

### Security
- **Every package name reaches brew as a name.** The downloads before a run, Restore's rollback steps, the bottle reinstall and adopting an app now put "--" before a name brew could read as an option, like upgrade, install and uninstall already did.
- **Apple silicon Macs use /opt/homebrew first.** When both /opt/homebrew and /usr/local have a brew, Tankard now runs this Mac's own one, /opt/homebrew/bin/brew, rather than the one in /usr/local, a folder other installers write to.
- **Check Brewfile… runs only the file it showed.** Tankard reads the Brewfile again right before brew runs it and refuses if it changed since the preview, and it reads only an ordinary file, never a pipe or a device.
- **Adding and removing taps passes the name as a name.** `brew tap` and `brew untap` also get "--" before a name brew could read as an option (Add Tap already refuses such names).
- **The password dialog finds its step directly.** It reads only the ticket of the brew run that asked, so other files in Tankard's ticket folder can no longer push that ticket aside; Tankard deletes files there that aren't tickets.

## [0.8.8]

### Highlights
- No blank package rows on macOS 15 after a search that matched nothing
- Quit and Relaunch Tankard work while a sheet is open
- The menu-bar panel closes after each action; a package row opens it
- Upgrade All counts packages it upgraded as dependencies

### Fixed
- **Blank package rows on macOS 15: the fix 0.8.7 began is completed.** In Installed, a search that matched nothing ("Not installed") and was then cleared or changed left the rows with only their badge, upgrade arrow and size, with no name or versions, until a switch to Discover and back. 0.8.7 changed a list to fixed row heights once its rows went to none; the rows it had already drawn were made for the other kind, and macOS 15 then gave every row's cells no width. A list now settles its row heights once, when it first appears, and keeps them.
- **Upgrade All counts what it upgraded along the way.** When upgrading one package made brew upgrade others as its dependencies or dependents (aws-c-auth bringing s2n, aws-c-http and awscli up to date), the later steps for those packages found them already installed and said another Homebrew command had done it; the summary read "7 upgraded, 7 already up to date" for a run that upgraded all 14. Those steps now count as upgraded by the run, the log says which earlier step upgraded them, and History says "upgraded earlier in this run" for them instead of "no change (already up to date)".
- **The dependency tree in a package's details opens from its label too,** not only from its arrow.
- **Relaunch Tankard (App Management) relaunches.** It closed the App Management sheet but left the run sheet's own flag set, so the empty sheet came straight back, invisible, before each attempt to quit; macOS refused to quit under it, the relaunch gave up, and the invisible sheet blocked every click until Force Quit. Quitting and relaunching now close every sheet in Tankard first.
- **"Run again" shows at the next launch, once.** After a relaunch for App Management, a launch that showed the saved list without asking brew didn't offer the operation; it popped up later, after some unrelated run, claiming "Tankard relaunched". The launch now reads brew and offers it right away, and a later run never brings it back.
- **⌘Q and Quit Tankard work over a sheet.** While a run's sheet was up, or a finished "Install complete" or Post-install notes sheet, Quit did nothing (0.8.6 had fixed it only for the Welcome sheet). While brew runs, Quit asks "Homebrew is still working… Quit anyway?" as it does without a sheet; otherwise it closes the sheet and quits.
- **Quitting from the Dock, AppleScript or a logout works over a sheet too.** The Dock's Quit and AppleScript's `quit` did nothing while a sheet was open (AppleScript got "User canceled"), and a logout or restart was likely held up the same way: macOS's quit request went straight to AppKit, which refuses under a sheet. It now does what ⌘Q does: while brew runs, "Homebrew is still working… Quit anyway?" (Keep Running answers AppleScript "User canceled" and keeps a logout from going ahead, as before); otherwise the sheet closes and Tankard quits.
- **The menu-bar panel closes after Open Tankard, Check Now and a click on a package.** It stayed open over the window, so a click on a package seemed to do nothing. A package opens the Upgrades list with it selected, like "and N more…"; Upgrade All and Check Now now sit together, Open Tankard below them; and the new version is always shown whole (a long old version is shortened in the middle instead of the line running off the panel).
- **A run's sheet fits the window.** A finished 15-step Restore was taller than the window, its Done button below the edge. Past five rows the package chips scroll, and the log shortens in a small window.
- **"Another Homebrew run was installing it".** Installing a package in Tankard while Terminal's brew installed the same one failed with brew's "Bottle destination already exists" and no explanation. Tankard now says another Homebrew run was probably installing it, and to retry once it has finished.
- **No more AppKit warning when a list changes a lot** ("Application performed a reentrant operation in its NSTableView delegate. This warning will become an assert in the future."). In Installed, widening or narrowing a search, going from Upgrades back to All or sorting by size logged it, up to a dozen times a session; a future macOS may turn it into a crash. A list that already had rows when it first appeared measured each row's height, and macOS re-entered its own row-height bookkeeping while the rows changed. Installed and Discover now hold their rows back for a moment when they appear, until the list is set to its fixed row height, so no list measures its rows any more; the blank-rows fix above still holds.
- **A failed refresh says what failed, and keeps saying it.** Offline, the banner quoted Homebrew's analytics notice and its request for donations (with a stray control character) instead of the lines that failed ("Fetching /opt/homebrew failed!", "Failed to download …"); it now quotes those. A later read that ran no `brew update` (the window coming to the front) also cleared "Last refresh failed", so the status bar went back to "Updated just now" alone while the catalog was still the old one; the failure now stays until the next update or Dismiss, after a relaunch too (it had gone at the next launch, with no update since).
- **The vulnerability scan's line stays after a relaunch.** "Scanned 55 · 2 vulnerable" left the status bar after a relaunch or a refresh, though the packages were still marked vulnerable; the status bar now shows the last saved scan.
- **Run sheets say what happened.** Cancelling the password dialog gave "Install finished with problems" and "The log below shows what brew printed"; it now says **Install cancelled** and that brew didn't run the step that needed the password. After a run with failures, the line under the title lists only what was done, which read like the whole run ("1 cask" for a Brewfile with a cask and a formula); it now says "Done: 1 cask". An install that can't reach the network, where brew sits at "Downloading bottle manifests" and retries for minutes, now says so after 30 seconds without progress.
- **Edit ▸ Find (⌘F)** puts the cursor in the search field of the list on screen (Installed, Discover or Services).
- **Search text after a theme change (macOS 15).** After Dracula and then System in Settings ▸ Appearance, Discover's search text stayed pale amber on white until a tab switch; the search field now takes the new theme's text colour at once.
- **Lists: the down arrow, the lock in Discover, stripes in full screen.** The down arrow in the search field now moves into the list, selecting the first row when none is. Discover shows the lock Installed shows for casks whose installer needs your password (zoom, for one). In full screen the row stripes stopped after the Available column; they now span the row.
- **Password steps: warned about, asked once, reported honestly.** Upgrade All didn't warn that hiddenbar would ask for the password: an upgrade runs the old version's uninstall, and brew removes its background (launchctl) service with sudo. Casks whose uninstall removes a background service, package receipts, a kernel extension or system files now get the lock and the plan's password note, and go last, like installer casks. Cancelling the dialog is final for that step: brew's later sudo calls for it no longer bring the dialog back (it came three times). A step brew finished without the part that needed the password no longer shows a plain ✓: the sheet says it was upgraded but brew couldn't remove its background service. And the dialog no longer adds a Tankard icon to the Dock each time: it is now an app of its own inside Tankard that never shows in the Dock.
- **Settings fits every language.** French, Spanish and Portuguese cut Settings at the window's edges ("érifier toutes les", headings missing their first letters); General now lines up like Upgrades, notes wrap, and wide rows break onto two lines. With HOMEBREW_NO_AUTO_UPDATE set, "Check for new versions in the background" now shows unchecked, and "Check every" is dimmed unless notifications still use it.
- **Back online, back to normal.** After a failed Refresh (offline, or a dead proxy), fixing the network or removing the proxy and pressing Refresh now works: Tankard reads brew's settings again on each Refresh, so the banner goes and the rows read again without a relaunch. While the last refresh had failed, the summary no longer says "Everything is up to date", and Health says when brew doctor couldn't finish instead of "printed no warnings".
- **The filter control and the keyboard.** With Full Keyboard Access on, opening the Upgrades list from the menu bar or a notification left the focus ring on "All", which looked selected while the list showed Upgrades. Each segmented control is now one keyboard stop with its own ring; the arrow keys change the selection.
- **VoiceOver and translations.** Decorative icons are hidden from VoiceOver (success marks read "selected", sheet icons read their symbol names), Settings' pop-ups and time field have names, and run and History marks say Done, Failed or Not run. Counts follow each language's plural rules ("0 service" in French), and the remaining untranslated strings are translated.
- **Smaller fixes.** A filter that hides the selected package clears the details pane. Sizes for packages installed since the last measurement fill in without a Refresh. Homebrew ▸ Upgrade Selected is now "Upgrade Package" (it upgrades the one selected package and is named after it once one is selected).

### Security
- **Check Brewfile… no longer runs the Brewfile to show it.** A Brewfile is a Ruby program, and brew bundle runs it as soon as it reads it. Tankard now shows the plain brew, cask, tap, mas and vscode lines it can read from the file's text, lists every other line as not read, and asks before brew checks the file, with a stronger warning for a file downloaded from the internet.
- **Test switches are off in the released app.** The launch settings Tankard's own tests and screenshots use, such as another program to run as brew, are ignored by the Developer ID signed Tankard, and Tankard runs brew only from /opt/homebrew or /usr/local.
- **The password dialog answers only Tankard's own step.** It now appears only for the brew run Tankard started for a step that may need your password, not for other programs running under Tankard.
- **Links from package information open only as web pages.** Homepages, release pages and advisories open only when they are http or https addresses, and the update check's release link must be https on github.com.
- **Package names always reach brew as names.** Names from a Brewfile that brew would read as options are left out, brew and git get "--" before names and addresses, and Copy as Brewfile leaves out names Homebrew wouldn't accept and quotes the rest safely.
- **Smaller hardening.** The Terminal scripts for the Homebrew menu and the installers are written to a new private file each time, and the Discover notice shows its text exactly as written.

## [0.8.7]

### Highlights
- Typing a letter in a package list jumps to the package with that name
- Show in Installed shows the package, even when a search would hide it
- Trust Tap… for a third-party tap that Homebrew won't read until you trust it
- Fewer blank rows on macOS 15; no needless brew read at launch on macOS 26

### Added
- **Trust Tap…** next to "This tap isn't trusted yet" (in the details of a package brew can't read, and under a run that failed for it). After the same confirmation as in Taps, which says that a tap's formulae and casks are its author's Ruby code and to trust only taps whose author you trust, it runs `brew trust --tap <tap>` and reads the list again (and the Taps list, if Tankard had read it).

### Fixed
- **Typing a letter in a package list selects the package whose name starts with it.** In Installed (every filter and search) and in Discover, typing jumped to some other row: the Mac matched the letters against other words in the row, such as a note ("No bottle: will compile from source" for "b"), not the name. Tankard now matches the names shown, ignoring case, and letters typed in quick succession narrow the search ("lu" selects lua).
- **A launch inside the hour shows the saved list again on macOS 26, without asking brew.** On macOS 26 the window came to the front before Tankard had loaded its saved list, so it saw no list, took it as out of date and read brew again at every launch (with "Scan for vulnerabilities on refresh" on, it scanned too). Coming to the front now waits until the launch has decided between the saved list and a fresh read.
- **Show in Installed shows the package in the list.** After a search in Installed (say "aws-c-auth"), installing something in Discover and clicking **Show in Installed** showed it in the details, but the list kept the old search and the package wasn't in it. Show in Installed now clears a search, and then a filter, that would hide the package, selects it and scrolls to it. The dependency links in the details do the same, and now scroll too.
- **The focus ring around "Details" sits on it.** In the Uninstall confirmation (and the other sheets with the commands under Details), the keyboard focus ring was drawn 20 points to the left, across the sheet's edge. Details is now drawn by Tankard, and its ring follows it.
- **"This tap isn't trusted yet", with the command that fixes it.** Homebrew 7 won't read a formula or cask from a third-party tap you haven't trusted ("Refusing to load … from untrusted tap …"). A run that failed for that said only "The log below shows what brew printed", and a banner (Pin, say) offered the command that had just failed. They now say **This tap isn't trusted yet** and give `brew trust --tap <tap>`. The details of a package that "can't be read" for that reason say so too, with the command. The list itself was never affected: brew still lists everything else.
- **Package rows draw blank on macOS 15 in fewer cases.** After a tab switch with a search active, a row in Installed or Discover could show only its badge and size, with no name or versions, until the next search or a relaunch. Tankard switched the list to fixed row heights at a moment when macOS 15 then gave the row's cells no width; it now does so only while the list is empty. That fixed the tab switch, but not a search that found nothing and was then cleared or changed, which still left blank rows; 0.8.8 completes the fix.

## [0.8.6]

### Highlights
- Adopt Apps matches apps by their ID and picks ESR, beta or older casks
- Discover now finds formulae and casks from the taps you added yourself
- Packages that brew can't read show up with the reason, not vanishing
- Self-updating apps stay out of Upgrade All unless you include them
- Stop Now also stops builds from source, and every sheet fits the window
- New ⌘U and ⇧⌘U shortcuts to upgrade, faster tooltips, counts that agree

### Added
- **Settings ▸ General ▸ Show the number of upgrades in the menu bar** (on by default). Off, the menu bar shows only the tankard, full when upgrades are ready; the number stays in its tooltip and in the menu.
- **Homebrew ▸ Upgrade All…** (⇧⌘U), which shows the plan first, and **Homebrew ▸ Upgrade** (⌘U), named after the package selected in Installed. Upgrading had no menu command or shortcut.

### Changed
- **Sheets fit the window.** Adopt Apps (620 points tall), Taps, Health, History, Restore Points, Clean Up and Remove Unused had fixed heights, taller than a small window, so their buttons could end up below its edge (Adopt's, even at the default size). Each is now its usual height when there is room and shorter when there isn't: the list scrolls, the buttons stay.
- **The list fits a narrow window.** At the smallest window size, sizes lost digits from the middle ("77…5") and a column header read "Grö". Below 900 points of width the details pane is narrower (224 instead of 272 points), and sizes are never cut.
- **VoiceOver and symbols.** The vulnerability tag reads "2 known vulnerabilities" (it read "Vulnerable: Vulnerable · 2"), "dep" reads "Installed as a dependency", History's ⓘ reads its hint, and the copy button's "Copied" is translated. "Can't uninstall: needed by…" shows a link symbol instead of the lock, which elsewhere means "needs your password". The toolbar tooltip names Services (⌘3).
- **Esc closes every sheet.** Health, History and Taps closed only with Return or Done, Adopt Apps' Done had no key at all; Esc now closes them all. Restore Points' **Restore…** no longer looks like the Return button (Return doesn't run it).
- **Discover finds packages from your own taps.** It used to search only Homebrew's main catalog (formulae.brew.sh), so a formula from a tap you added, even one added in Tankard a moment before, was "No matches". The formulae and casks of every tap outside `homebrew/` are now read from the tap on this Mac (in the background, and again only when a tap changes, including a tap added or removed in Terminal: Discover notices it when it opens, when the window comes to the front and on Refresh) and searched with the rest; their versions come from brew when you look at them. An empty search says where it looked, with **Taps…** to add the tap a package comes from.
- **The marks at the end of a row sit together.** The ⟳ for apps that update themselves moved from after the name to the end of the row, next to the password lock and the Electron ⓘ: always in that order, evenly spaced, the same size.
- **Package names no longer collapse to "…" next to their badges.** The name keeps at least its first 12 characters (all of it when it fits); "dep", "pinned", "Deprecated" and "Vulnerable · 4" shrink to their icons in a narrow column, and leave when even those don't fit. The name's tooltip lists them.
- **Tooltips come up faster**: after about a third of a second instead of 1.5 s, in Tankard only (set in memory at launch; nothing is written to your settings, and a delay you set yourself with `defaults write` still wins).

### Fixed
- **Discover says when an install will trust a tap.** Installing a formula from a tap you don't trust makes brew trust that formula ("Trusted formula steipete/tap/sonoscli"); Discover didn't mention it. Under the install command (and in the compile confirmation) it now says "Installing runs code from the tap steipete/tap and trusts it for this formula." when brew has refused that tap or the Taps list marks it untrusted. A cask from such a tap says "…for this cask." (brew trusts the cask the same way).
- **Discover tells a ready-made download from a build.** A formula from a third-party tap with no bottle was always "No bottle: compiles", and the result said "1 build from source", even when the formula downloads a finished program for macOS (steipete/tap/sonoscli installed in a second). Such a formula (a macOS or Mac-processor download, nothing built) now says **Downloads a ready-made program**, installs without the compile warning, and the result counts it as "1 ready-made program". Its version comes from the formula file when brew can't read the tap.
- **No Pin for a package Homebrew can't read, and a failed pin isn't a failed refresh.** Pin was offered for a package from an untrusted tap, `brew pin` failed ("Refusing to load formula…"), and the status bar then said "Last refresh failed" with "Showing the last data Tankard read", although the list was current. Pin and Unpin are no longer offered for such a package, and those two lines appear only when reading brew's status failed.
- **⌘Q quits while the Welcome sheet is open**, and Esc on it counts as Done. ⌘Q did nothing there (macOS doesn't quit an app with a sheet open), and Esc closed the Welcome without marking it done, so it came back at every launch. With no brew command running, Quit Tankard now closes any open sheet first; with one running, it asks as before.
- **A package brew upgraded no longer shows as failed because brew failed on the next package.** With a pinned dependency, `brew upgrade aws-c-auth` upgraded aws-c-auth, then refused a package that depends on it and exited 1; Tankard said "6 failed" (History "failed (exit 1)") when 4 of them were upgraded, and Retry Failed found only 2 to retry. After a run with failed steps, Tankard reads the installed versions again before it reports: a package that is now newer counts as upgraded, History says "upgraded (brew then exited 1 over another package)", and the summary, History and Retry Failed agree. A package counts as upgraded only when its new version is installed and linked (keg-only formulae aside) and brew's output shows no failed link or post-install step for it; "over another package" only when brew's error names one. Quitting during that check ("Checking what brew upgraded…") no longer makes the next launch offer to resume the finished run.
- **Stop Now stops a build from source within seconds.** brew builds in a session of its own, which the interrupt didn't reach; brew waited for the build, and Stop Now took about 16 seconds and ended with a forced stop that can cut brew's own clean-up short. The interrupt now reaches the build too. Once brew has exited, Stop Now sends nothing more: its later signals used to fire anyway, by process id, and could reach a process that had since been given the same id.
- **A failed download and a failed build are told apart.** A download the server doesn't have (404) says "The download isn't on the server" and isn't offered for Retry (the same address fails the same way; Check Now may bring a new one); a failed build from source says "The build from source failed".
- **Restore Points drops the point of a run that changed nothing.** One was saved before every run, even one where brew found everything already up to date, so a morning of small runs left eight near-identical points. After a run that upgraded nothing, the point is deleted only when a fresh read of what is installed matches it, so a failed or stopped run keeps its point when brew upgraded dependencies before the package failed.
- **"No bottle yet" for a formula from a third-party tap** promised a bottle that may never come; it now says "No bottle", and the details say its tap has none for this Mac.
- **Sizes are written one way, in your language's style.** The Clean Up sheet showed brew's "187.6MB", Tankard's "422,3 MB" and the list's "77.3 MB" side by side, with two different decimal marks in German. Every size now reads "77,3 MB" in German, "77.3 MB" in English.
- **The vulnerability scan's count matches the Vulnerable filter.** The status and menu bars said "Scanned 142 · found 13" beside a filter of "1 vulnerable": brew's findings include formulae upgraded since. The line now counts installed packages at the version brew checked, and says what it found: "Scanned 142 · 1 vulnerable".
- **The upgrade count agrees with the Upgrade button and the menu bar.** With pinned packages, the header said "5 upgrades ready" while the button said "Up to date". It now counts what Upgrade All takes, and adds "· 2 not included" for pinned packages, skipped versions and apps left to their own updater. Such a package's details say "Newer version: 3.54.0 → 3.54.1 (pinned: upgrades leave it)" instead of "Upgrade ready".
- **Translations:** the upgrade plan's "1 has no bottle…" put the English "has"/"have" into every language ("1 has keine Bottle … und werden"); it is now one whole sentence per count. Japanese and Korean "Installed as" read "install name"; now "インストール方法" / "설치 방식".
- **More whole sentences and local dates.** Discover's "Install … from source?" was four fragments glued together ("…brewがコンパイルします、および1個の依存関係"), the details' "Poured from … release" three; each is now one sentence per language. Japanese "Updated just now" read "updated 'just now'"; it now reads "更新: たった今". Automatic-update times use your language's date and clock style ("16. Nov., 06:04" in German, 12-hour where that's the norm), as History does. The "up to date" result of Check for Tankard Updates no longer repeats the version.
- **A failed run says "finished with problems" in its heading too**, as its window title and notification do (it said "finished with errors" there).
- **Changes made in Terminal show up when you come back.** Tankard re-read brew only when its last read was over an hour old, so a `brew install` in Terminal stayed invisible for up to an hour, and so did "The last upgrade didn't finish" after a crash. It now also reads again at launch and whenever the window comes to the front if brew's Cellar, Caskroom or opt folder changed since its last read (a few file-date checks; nothing is run), and at launch when an interrupted upgrade is waiting to be offered. That includes a cask upgraded in Terminal (its new version folder sits inside Caskroom/<cask>, so each cask's folder is checked too) and `brew pin`/`unpin`, which change only var/homebrew/pinned.
- **Tankard no longer takes credit for an upgrade done in Terminal.** When `brew upgrade` in Terminal held brew's lock, Tankard waited, ran again, got brew's "already installed", and said "Upgrade complete · 1 build from source", with "succeeded" in History. It now says **Already up to date (done elsewhere)**, counts such packages as "already up to date" rather than upgraded or built, and History says "no change (already up to date)".
- **"Include self-updating apps" off now leaves them out.** Homebrew 7 lists an app that updates itself (Chrome, VS Code, Cursor) as outdated whenever the app is older than the cask, so with the setting off, which says they are left out, Upgrade All still quit and replaced them. Off, they now show their newer version with ⟳ but stay out of Upgrade All, the counts, notifications and automatic updates; select one and click Upgrade to upgrade it anyway. "Homebrew updates it" for one app still wins. The setting's note says this.
- **"Allow Tankard to update apps" no longer starts the upgrade from "Not now".** The sheet that comes up before the first app change now has **Cancel** (runs nothing, and the sheet comes back next time), **Skip Apps, Upgrade N Others** (only the packages that don't change apps) and **Continue Without It** (everything, as "Not now" did), besides Open System Settings and I've done this.
- **Packages Homebrew can't read no longer vanish.** A formula from a tap you don't trust, or one its tap renamed (obsidian-cli, now notesmd-cli), is left out of what brew lists, so Tankard didn't show it, its tap read "0 installed" and Remove was offered (brew's own check misses it too). Tankard now finds it in the Cellar or Caskroom: it shows in Installed marked **can't be read**, with brew's reason in its details ("Refusing to load formula … from untrusted tap …") and in Health. The Taps sheet counts it, and Remove stays blocked with the reason.
- **Adopt Apps no longer matches a different app with the same name.** A "Copilot.app" that wasn't the one the copilot-money cask installs was offered for adopting as copilot-money. A cask that names app IDs (in what it quits, unloads or deletes, such as `~/Library/Containers/com.copilot.production`) now matches only an app with one of those IDs; any other app with the same name is listed under **No cask** as "possibly a different app, not offered", with both IDs. Each match says what matched: **Matched by app ID**, **Matched by name and website** or **Matched by name only — check before adopting** (never ticked for you).
- **Adopt Apps picks the right release line and ticks less.** From a check of every Homebrew cask: Firefox ESR, Thunderbird ESR, Parallels Desktop 18, Beyond Compare 4, Little Snitch 5, Godot 3, LibreOffice (still), Blender LTS and beta builds were matched to the main cask, ticked, and would have moved to another version line (sometimes a paid upgrade) on the next brew upgrade. Tankard now picks the cask whose version fits the app, and an app that several casks install is never ticked for you: the row says which one fits, and the confirmation names the others. The copyable `brew install --cask --force` shows only when one cask fits.
- **Apps that update themselves are adopted only on an app-ID match.** brew adopts them without comparing anything, so a name or developer match now shows under **Can't adopt** with the reason.
- **Shared ID prefixes no longer count as the same developer** (com.electron, com.todesktop, uk.co, jp.co and others), and a renamed app found by its ID is no longer matched through another cask's cleanup list (Microsoft Word to Bookends).
- **Hand-installed apps are no longer hidden as "already from Homebrew"** because another installed cask quits their ID (one cask's quit list named a different app; Wondershare UniConverter's quits Chrome). A quit ID now counts only for an app with that cask's name.
- "Needs update first" on a name-only match says it may be a different app, not an older version.

## [0.8.5]

### Highlights
- Upgrade All from the menu bar runs in a small window of its own
- Builds from source show how long they have taken so far
- Apps that need your password show a lock and upgrade last
- Tankard warns before an upgrade closes apps you have open
- Clean Up keeps the old versions that Restore Points needs
- Calmer Health and History: no red alarms for harmless notes

### Added
- **Long builds show their time.** While a package builds from source, the upgrade sheet and the progress window say "Building from source… 4 min so far". After you have built the same formula from source on this Mac before, it adds an estimate: "(last time on this Mac: about 15 min)". brew doesn't estimate builds itself, so with no earlier build only the time so far shows.
- **Discover says when apps (casks) are turned off.** An Intelbrew Mac set up without casks can't install apps like Firefox or VLC. Discover now explains this in a banner, and **Turn On Apps…** runs `brew tap homebrew/cask` after asking, the same thing the Intelbrew installer does (a one-time download of about 620 MB). Close the banner to hide it.
- **A lock marks casks that need your password.** Casks whose installer asks for the administrator password show a small lock at the end of their row in Installed and Upgrades, in the upgrade plan and in the running upgrade (tooltip "Needs your password to upgrade").
- **Upgrade All runs password casks last**, so the password dialogs come at the end instead of in the middle of the run. A cask that depends on one of them moves with it; nothing else changes order.
- **Upgrade Now in the Auto-update log** for casks an automatic run skipped because they need your password: it starts a normal upgrade of those casks (the plan, then the password dialog).
- **Restore Points says when rollback can't work.** While "Keep the previous version after upgrades" is off, a banner at the top says rolling back needs the old version and Tankard isn't keeping them, with **Keep Old Versions** to turn the setting on. An upgrade whose old version is gone says "Old version removed by cleanup", and so does the confirmation's list of what it leaves out.
- **Electron apps on a Mac Pro (Late 2013).** On a Mac Pro 6,1 running macOS 13 or later (through OpenCore Legacy Patcher), installed apps built with Electron get an orange ⓘ in the list ("Electron app: may draw incorrectly on this Mac's graphics card"), and their details say why and show the app's Chromium version. Information only: Tankard doesn't change the app. Nothing is checked on any other Mac, and the Chromium version is read only when you open the app's details.
- **Upgrade warns before it closes open apps.** Upgrading an app that is open now (Google Chrome, VS Code) first shows the plan with "These apps will be closed during the upgrade and opened again afterwards: Google Chrome, Visual Studio Code. Save your work in them first." and **Upgrade** / **Cancel**, from the window and from the menu-bar panel. Formula-only upgrades, and upgrades with "Don't quit running apps during upgrades" on, don't ask.
- **Discover explains an empty search while apps are off.** With apps (casks) turned off, a search that finds nothing ("firefox") says the app may simply be in the app catalog that isn't turned on, with **Turn On Apps…**, even after the banner was closed. Nothing is looked up online.
- **Help ▸ Homebrew Words Explained** opens a new glossary in the guide: formula, cask, bottle, tap, keg, pinned, poured, build from source, dependency, Restore Point, Intelbrew and more, in plain words.

### Changed
- **Upgrade All in the menu-bar panel no longer opens the whole Tankard window.** The menu closes and the upgrade shows in a small window of its own, in the middle of the screen: the same list, progress, log, compile plan and Stop buttons as the sheet, plus **Show in Tankard** to move the run (the same one, nothing restarts) into the main window. A run that finishes cleanly closes it after a moment, with a "Tankard upgraded N packages" notification when notifications are on; a failure or a stop keeps it open with **Close**. The same goes for a row's Upgrade. With the Tankard window already in front, the sheet opens on it as before. Closing the small window while brew runs only hides it; **Show Upgrade Progress** in the menu-bar panel brings it back.
- **Scheduled checks wait for the Mac to be awake and online.** The background `brew update`, the new-upgrades check and automatic updates no longer start while the Mac sleeps or has no network; after a wake they wait for the network and check once. A scheduled `brew update` is stopped after 15 minutes, or when the Mac goes to sleep, and an automatic upgrade step after an hour (time the Mac spends asleep doesn't count).
- **Every row in Installed and Discover is one line, 30 points high.** What used to be a second line (a compile warning, a bottle on offer, a note such as "Tap has 1.5.7", Discover's description) now follows the name, cut short in a narrow column, with all of it in the tooltip.
- **Remove Unused Dependencies is safer.** Return no longer removes anything (no default button). Each package shows its description and a checkbox: untick one to keep it, and Tankard marks it as installed by you (`brew tab --installed-on-request`, Homebrew's own way), so later clean-ups leave it too. Tools people often use directly in Terminal (python, node, ruby…) carry a note.
- **Restore Points' confirmation is in words** ("Put wget back", "Return xz to 5.8.2 and pin it there"); the brew commands are under **Details**. The Terminal route for a removed old version is folded under **Advanced**, and the reasons a rollback can't run are plain sentences.
- **Health doesn't sound alarms for harmless notes.** Known harmless `brew doctor` notes (files Homebrew didn't install, an older Command Line Tools, broken links, deprecated packages…) show as neutral information; the rest, and unknown ones, in yellow, never red. Broken links get a **Clean Up…** button and an outdated Command Line Tools **Open Software Update**, with the command under Details.
- **Plainer words throughout.** Tooltips and setting notes say what happens instead of naming brew commands or `HOMEBREW_*` variables (the technical detail moved to the guide's Settings reference). The uninstall sheet's command is under **Details**; uninstalling an app says "Deletes Google Chrome from Applications. Your settings and data for it stay on this Mac.", with a red Uninstall button. The copy-command buttons have a VoiceOver label. The status bar says "Intelbrew is up to date" instead of "Fork: current".

### Fixed
- **Clean Up no longer removes the old versions Restore Points needs.** While "Keep the previous version after upgrades" is on, Clean Up leaves those formulae's old versions alone (it runs with `HOMEBREW_NO_CLEANUP_FORMULAE`, shown in the command) and says so. Old versions it would still remove are listed under "Removes old versions you could roll back to", and Return no longer runs it then. The sheet no longer says "Nothing you use is removed". When your brew.env sets its own `HOMEBREW_NO_CLEANUP_FORMULAE`, that list decides (Homebrew reads it last) and the sheet says so instead of promising to keep anything.
- **One History entry Tankard can't read no longer empties History.** Entries are read one by one: an unknown result shows as "result unknown", and a broken entry is skipped. A file with entries Tankard couldn't read is kept beside it (`history.json.unreadable-<date>`) before anything is written; the next command used to overwrite it (5,000 entries became 2). The Auto-update log works the same way.
- **Restoring a Brewfile keeps a tap's own URL.** For `tap "user/repo", "https://…"`, Add Tap… used to clone GitHub's default remote. The plan now shows the URL and Add Tap… uses it. **Install with Tankard** waits until the Brewfile's taps are added.
- **Discover says what went wrong when the catalog can't load**, in a sentence ("couldn't reach the network…"), with **Try Again** and the system's error under **Details**, instead of a page of error text.
- **Open Tankard in the menu bar brings back a minimized window** instead of opening a second one.
- **The Upgrades filter's skip button shows the plan first.** "Upgrade N with bottles" started at once, so it skipped the warning about open apps that will be closed and the password plan, and it counted apps (casks) as "with bottles". It is now **Upgrade N without building from source** and opens the upgrade plan with the packages that would build from source already skipped.
- **Smaller fixes:** a restore with nothing to run says why instead of "Run 0 brew commands?"; Remove Tap also stops trusting the tap (`brew untrust --tap`, then `brew untap`), so adding it again asks again; uninstalling a formula with two versions shows "bh-a 1.2" and "bh-a 1.0", not the name twice; a Discover search stops when you type the next letter, and only the first 256 characters are searched; the Services command box shows `brew services stop php`, without `--`.
- **No more stack of red failures in History after a night with the lid closed.** A scheduled check that couldn't finish (offline, another Homebrew command running, sleep, too slow) is one gray line, such as "Scheduled check didn't run: offline. Will retry. (3 times)", not a failure each time. A failed background update is no longer followed straight away by a second `brew update`, which then failed with "Another Homebrew command is running". Refresh and anything you start still report failures in full.
- **Adopt Apps no longer lists apps Homebrew already installed with an installer package** (Microsoft Word, Excel, Outlook, PowerPoint, Teams, Windows App). These casks name no app, so Tankard didn't see that the app was theirs and listed it under "Can't adopt". Now an app counts as Homebrew's when an installed cask's installer receipt put it there, its uninstall removes it, or its uninstall/zap names the app's bundle id and the app has the cask's name.
- **No more AppKit warning when the list changes a lot** ("Application performed a reentrant operation in its NSTableView delegate."), logged on every switch from a filter back to All (Upgrades → All), on clearing a search in a long list, and on some Discover searches. Rows of different heights made AppKit resize the table while it was still measuring rows; with one row height it measures none.
- **The Tankard window can't take over the small upgrade window's run.** While that window shows a run, its results or a compile plan, the Tankard window's Upgrade, Uninstall, Install and Replace buttons wait (their help says why), as they did behind the sheet. Before, an Uninstall started there replaced a failed run's results and ran out of sight, and a plan left open there did nothing when confirmed. The button at the bottom right of the Tankard window moves the run into it instead. A hidden run that failed and hasn't been looked at is kept the same way: the Homebrew and File menus wait, and Clean Up, Remove Unused, Restore, Taps, Brewfile, Adopt and Turn On Apps start nothing and say why, so its notification still opens its results.
- **Show Upgrade Progress always brings the upgrade window to the front**, also when other apps' windows cover it.
- **Post-install notes from a menu-bar upgrade show in the upgrade window**, which then stays open until you click Done. Before, they went to a Tankard window that might be closed, and the Homebrew and File menus stayed greyed out with nothing on screen.
- **"The Tankard window is in front" no longer counts a window covered by another app or on another Space**, nor one that is open only because the menu-bar click activated Tankard: Upgrade All then uses the small window.
- **Closing the upgrade window mid-run says that brew keeps going** (once per session), and a hidden run posts a notification when it finishes, done or with problems. The menu-bar line reads Show Upgrade Progress, Show Upgrade Results or Show Upgrade Plan, and goes back to Upgrade All once the results are closed.
- **The upgrade window remembers where you put it** until Tankard quits, opens on the screen you're using and on the current Space (also over a full-screen app).
- **The "Tankard upgraded N packages" notification follows macOS's notification setting for Tankard**, not the "new upgrades" setting.
- **The upgrade window fits each page.** It stayed 600×400 whatever it showed, so a run lost its title and its whole button row (Stop, Show in Tankard, Retry, Close): a failed menu-bar upgrade had no visible way out. It now takes each page's size (plan, run, results, notes), up to the screen's height, past which the page scrolls. `Scripts/panel-check.sh` renders every page and checks the title and buttons are inside the window.
- **The upgrade window is named for what it shows**: "Upgrading 3 packages", then "Upgrade finished" or "Upgrade finished with problems", not a second "Tankard".
- **A menu-bar Upgrade never starts a run behind a plan or another sheet**: it shows what is already up instead.
- **Uninstalling every version of a formula counts in plain words**: "2 uninstalled (4 versions)" beside "4 of 4 versions", and each step's chip names the version brew removed ("xz 5.8.3"; "xz (1 of 2)" until brew says).
- A lock-wait test that failed under a loaded test run now waits on the queue's events instead of a clock.
- **Remove Unused Dependencies removes nothing when keeping a package fails.** If marking an unticked package as installed by you (`brew tab`) fails, the removal no longer runs anyway (it would have removed that package): the sheet says "Nothing was removed because keeping python failed."
- **Check for Tankard Updates… shows the release notes as a short list**, not one long paragraph: the headings (Added, Changed, Fixed), one line per change, "…and N more", and **Full Release Notes** to open the release page.
- **Demo, snapshot and script runs no longer save the window frame into Tankard's real settings** (`NSWindow Frame main-AppWindow-1`, open since the 0.8.3 review).

## [0.8.4]

### Added
- **Automatic updates wait for brew and ask before quitting.** A step that finds a Terminal brew holding Homebrew's lock waits for it quietly (up to 15 minutes, logged) instead of failing, and is listed as skipped ("Homebrew was busy") if it is still busy. Quitting Tankard while an automatic run is upgrading asks first ("Tankard is upgrading xz automatically (3 of 7). Quit anyway?"); the steps not run are done by the next automatic run.
- **Your shell profile's proxy settings reach brew** (`http_proxy`, `https_proxy`, `all_proxy`, `no_proxy` and the forms brew keeps). Health ▸ Environment lists them with any password masked.
- **Health warns about brew.env settings that override Tankard**, one row each with the reason: the dependents check, the Intelbrew remotes, `HOMEBREW_NO_AUTOREMOVE`, `HOMEBREW_CASK_OPTS`, `SUDO_ASKPASS` and others.

### Changed
- **The password dialog is centered and shorter**, like a modern macOS alert: "Tankard needs your password", one line for what it's for ("To upgrade windows-app."), and the brew command under **Details**. A long list names two packages and the rest as a count ("To upgrade xz, wget and 7 more.").
- **A brew.env `SUDO_ASKPASS` that points to another program wins over Tankard's dialog**, so Tankard no longer offers its own: a step that needs your password says to run it in Terminal, with the command. Automatic updates skip cask steps that could ask for a password when brew.env sets another helper or clears `HOMEBREW_NO_SUDO`.
- **Tankard reads the brew.env brew reads**, including the one under `XDG_CONFIG_HOME` (or `HOMEBREW_XDG_CONFIG_HOME`), and passes those settings to brew.
- **Help ▸ Tankard Help opens the guide for your version** of Tankard, not the latest one.
- **The Discover header shows the search term**: '2 results for "wget"', not for the whole pasted `brew install wget`.

### Fixed
- **"Upgrade N with bottles" no longer cut off** in the Upgrades header at the default window width (German especially).
- **Proxy passwords are masked** in upgrade.log, History, the Auto-update Log and notifications.
- **Relaunch no longer carries debug settings over** to the new copy (demo, snapshot or script mode).
- **Uninstall removes every installed version.** With two versions of a formula (after an upgrade with "Keep the previous version", or a rollback), Uninstall and Unpin and Uninstall removed only the newest, said "Uninstall complete", and the older one came back unlinked as an upgrade. Now Tankard runs `brew uninstall` once per version (each with brew's usual checks), the confirmation says "Removes all installed versions of x (1.0, 1.1)", and after the run it checks what is still installed: anything left shows as "Uninstall incomplete" with the versions, never as complete.
- **The Homebrew and File menus wait while brew runs or a sheet is open.** Scan for Vulnerabilities, Health…, Taps…, Adopt Apps… and Restore Points… stayed enabled during an upgrade, and with a sheet such as History open every item was enabled, Clean Up… and Uninstall Homebrew… included. They are now greyed out until the run ends (shown or hidden) and the sheet closes; History… stays available during a hidden run.
- **No more AppKit warning at launch** ("Application performed a reentrant operation in its NSTableView delegate. This warning will become an assert in the future."), logged on every launch with a real package list; a future macOS may turn it into a crash. The Installed list now fills one screenful first and the rest a moment later.
- **A cask's detail says what it installs**: fonts, a command-line tool, an installer package or a plug-in, from the cask's artifacts. A font cask used to say "installs the vendor's app".
- **The menu-bar panel shows both versions** ("3.29.15 → 3.30.14"): a cask version's build or commit-hash suffix is left out (kept, shortened, when only it changes), a long package name gives way first, and a pair that still doesn't fit is cut in the middle, not from the front. The full versions are in the tooltip.
- **A sheet that finished with errors says what was done**, not the plan: a failed download no longer reads "1 build from source". When nothing finished it says why, if brew's output shows it.
- **No more orange "If brew needs sudo…" line on every cask upgrade.** The password note shows for casks that need it (the same rule as the plan and the dialog), or once brew's output says it runs sudo.
- **Wording**: About no longer splits "BSD-2-Clause" across two lines; context-menu items that open a confirmation end in "…" and name the package ("Install node-red (compiles)…"), and Skip Version reads the same in the detail pane and the context menu.
- **The menu-bar panel should no longer leave a gap** when rows disappear while it is open (an upgrade or install finished): it now shrinks to its content, staying under the menu bar. Not yet confirmed on a real Mac; tell us if you still see it.
- **A cask's "Installed on" date is no longer a day late in the evening** (west of Greenwich). brew reports a cask's install time as the UTC clock read as local time; Tankard now undoes that offset, only when the cask's install folder shows brew's value is shifted (so a fixed brew isn't corrected twice). Formula dates were already right.
- **Pinned rows say "pinned" once**: the badge next to the name stays; the grey "Pinned" line under it is gone, leaving that line for notes like "Bottle available".

### For contributors
- `Scripts/launch-check.sh` fails a run that logs the NSTableView reentrancy warning, and `--log DIR` keeps each run's output.
- The tests delete the UserDefaults suites they create; a run used to leave a few hundred plists in ~/Library/Preferences. The e2e and theme-geometry scripts no longer write the real settings domain, and `Scripts/e2e-selfupdate.sh` checks real evidence instead of passing on a pid count.
- Demo mode reads nothing from this Mac's brew: no Caskroom install-folder dates, no keg checks for Show in Finder, no Tankard cask check, no symlink resolution of profile paths. A test runs the demo against a stand-in prefix with decoys and checks it.
- Script runs (`TANKARD_E2E=1`) no longer save the window frame into the real `net.mindtricks.tankard` domain when they resize the window. `Scripts/e2e.sh` runs a re-signed copy with a bundle identifier of its own (`net.mindtricks.tankard.e2e.app.<pid>`), so the keys AppKit keeps there (window frame, menu-bar item) land in a throwaway domain, and the run fails if the real domain's plist changed (`--real-id` runs the app as given).

## [0.8.3]

### Added
- **Casks that need your administrator password install and upgrade from Tankard.** A cask whose `.pkg` installer brew runs with `sudo` (Windows App, for one) used to fail with "This step needs administrator rights, which Tankard can't ask for". Now Tankard shows a password dialog that names the cask and the command; the password goes straight to sudo and is never stored. **Cancel** (or three wrong passwords) leaves the step undone and the sheet shows the Terminal command, as before. The upgrade plan and the uninstall confirmation say "needs your administrator password" before anything starts. Tankard still never runs sudo itself: brew's sudo asks through `SUDO_ASKPASS`, set only for cask installs, upgrades, reinstalls, adopts and uninstalls.
- **Parallel downloads.** Upgrade All, an upgrade of a selection, a Brewfile's missing packages and automatic updates download their bottles and casks first, in parallel, with one `brew fetch`, then upgrade one at a time from the cache as before. The sheet shows "Downloading 4 of 9 · 120.0 of 410.0 MB". Your `HOMEBREW_DOWNLOAD_CONCURRENCY` is respected. A failed download fails no package by itself; each step downloads what's missing.
- **Stop Now on every running sheet**, not only multi-package runs. While brew may be changing a package it asks first; brew then undoes the unfinished step.
- **Waiting for another brew instead of failing.** When a brew in Terminal holds Homebrew's lock, the step waits ("Waiting for another Homebrew command to finish…") and runs once the lock is free, for up to 15 minutes. Stop Now ends the wait.
- **Quitting mid-run asks first** ("Homebrew is still upgrading xz (3 of 7). Quit anyway?") with Keep Running, Stop After Current and Quit, and Quit Now. Packages an upgrade run didn't reach because Tankard quit or crashed are offered at the next launch: **Upgrade the Remaining N Packages**, through the usual upgrade plan.
- **Retry in the sheet**: **Retry**, **Retry Failed (N)**, or Retry on a failed package, back through the usual plan. Under the log, one plain next step for a lock, the network, a full disk, folders brew can't write, or a checksum mismatch.
- **The menu-bar panel opens what you click**: a package row opens it in Tankard, selected and scrolled into view; "N upgrades ready" opens Upgrades, and the finished scan line opens Vulnerable.
- **Clicking an upgrades notification opens Installed ▸ Upgrades.** Its **Upgrade All…** action opens the upgrade plan (nothing runs until you confirm), and **Later** dismisses it.
- **Search**: a pasted brew command (`brew install foo`, also behind a `$` or a full path to brew) searches for the package. An Installed search with no match offers **Search Discover for "x"**.
- **Homebrew ▸ Health ▸ Environment** lists every `HOMEBREW_*` setting, where it comes from, and whether Tankard's brew gets it, with the reason when it doesn't. It warns when brew.env's `HOMEBREW_CASK_OPTS` has options Tankard would drop, since brew.env wins.
- **Automatic updates pause when a brew.env file turns off brew's dependents check** (`HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK`), which their safe mode relies on. The menu bar, Settings and the Auto-update log say why; manual upgrades still run.

### Changed
- **Automatic updates never ask for a password.** Safe mode skips casks whose installer needs it ("needs your administrator password; upgrade it by hand"), and brew is told not to run sudo at all during an automatic run (`HOMEBREW_NO_SUDO=1`). If your Mac is set up for passwordless sudo, automatic updates used to upgrade those casks; now they are skipped and listed in the Auto-update Log, and you upgrade them by hand.
- **The password dialog answers only Tankard's own brew run.** It checks that it was started by the real `/usr/bin/sudo` under this copy of Tankard (and, in signed releases, Tankard's signature) and refuses anything else without showing a window.
- **`HOMEBREW_CASK_OPTS` passes only `--require-sha` and `--language=`.** `--appdir` and the other folder options would move apps out of where Adopt Apps and the App Management check look, so they are dropped; Health ▸ Environment lists each one.

### Fixed
- **Relaunch after Upgrade with Homebrew crashed the old Tankard** (EXC_BREAKPOINT): the completion handler of NSWorkspace's `openApplication` was isolated to the main actor, but LaunchServices called it on its own queue. Relaunch now closes any open sheet, quits, and then opens the new version, so two copies never run at once.
- **Upgrading from 0.8.1 or 0.8.2 with Check for Tankard Updates**: after the new version opens, the old one may show a "quit unexpectedly" report. It's harmless, and 0.8.3 fixes it. If two Tankards stay open, quit both and open Tankard again.
- **Only one Tankard runs.** An older copy still open after an update is asked to quit (never forced), and opening Tankard a second time brings the running one to the front.
- **Check for Tankard Updates offered Download instead of Upgrade with Homebrew** when Tankard's cached package list was still fresh but didn't include the Tankard cask yet.
- **Your `HOMEBREW_*` settings from a shell profile now reach brew.** Before, the brew Tankard runs saw none of them (only brew.env), so `HOMEBREW_NO_ANALYTICS=1` in `~/.zshrc` was dropped and installs from Tankard sent analytics you'd turned off. Privacy and behavior settings on an explicit list now pass; settings that change where brew installs or what it trusts, mirrors, tokens and unknown names don't.
- **Stop Now right after a step starts now stops it.** Pressed in the instant before brew had started, it sent no signal and the step ran to the end.
- **The Run Again offer after relaunching for App Management could be lost** when a status read was still running in the old window as it quit.
- **Stop Now gives brew time to undo the step.** Tankard interrupts brew as Ctrl-C does and waits 15 seconds before forcing it; before, brew was killed 2 seconds after being told to stop, which could cut its own rollback short.

### For contributors
- CI runs the tests (`.github/workflows/tests.yml`) on pushes to main and release branches and on pull requests that change code.
- `Scripts/e2e.sh prefetch`: two throwaway casks upgraded through one `brew fetch`, from a throttled local server. New e2e steps for the self-update (check-updates, upgrade-self, expect-quiet, open-sheet, relaunch), and `Scripts/e2e-selfupdate.sh` covers the Relaunch with a sheet open, a double launch and a stale copy on a throwaway local tap.
- Opt-in real-brew checks: `TANKARD_REAL_CANCEL_CASK` (Stop Now mid-download), `TANKARD_REAL_LOCK_FORMULA` (the lock wait) and `TANKARD_REAL_ENV=1` (the environment policy).

## [0.8.2]

### Changed
- **The filter bar shows what has something in it.** All and Upgrades are always there; **Bottle available**, **From source** and **Newer** appear only when a package matches (the one you're on stays until you leave it), and Bottle available sits next to Upgrades.
- **The More menu** lists **Vulnerable** first, shows a count on every item, and greys out the empty ones.
- **Requested only is now Installed by you**, and it means what it says: every package you installed yourself (brew's installed-on-request), including ones another package also needs. Before, those were left out.
- **Refresh and Check Now say what they found.** The status bar shows "N new upgrades" or "No new upgrades" for a few seconds. With **Notify me about new upgrades** on and the Tankard window not in front, they post a notification too; before, only the background check did. Upgrades seen this way aren't announced again.
- With notifications off, the first Refresh that finds new upgrades adds a one-time hint to turn them on in Settings ▸ General.
- Settings ▸ General warns when notifications are off for Tankard in System Settings, with **Open Notification Settings**.
- **Clearer wording** across the app: plainer explanations of bottles, keg-only, taps, pins and deprecation; title case on buttons (Check Again, Copy Command, Replace with Bottle…); **Upgrade All** named the same everywhere; **Untrust** is now **Stop Trusting**; US spelling.
- **The user guide** (Help ▸ Tankard Help) is rewritten as a task-based guide with a settings and menu reference; contributor detail moved to docs/architecture.md. The install help covers macOS 15's **Open Anyway** step.

### Fixed
- Notifications now show as banners while Tankard is the active app.
- German showed English inside a sentence ("A newer version ist verfügbar"), and used two words for "pinned".

## [0.8.1]

### Added
- **The Vulnerable filter offers the scan where the list is.** A header above the list shows the last scan ("Scanned 42 · found 2 · 5 min ago", or "Not scanned yet") with **Scan Now**; while a scan runs, its progress and **Stop**. An empty list says why ("No scan yet", "No known vulnerabilities", "Scan failed") with Scan Now. Before, the only ways to scan were the Homebrew menu and Settings. **Upgrade N** moved into that header too, so the summary strip keeps its text in narrow windows.
- **Tankard ▸ Check for Tankard Updates…**: asks GitHub once for the latest release, only when you choose it. A newer version shows its release notes and **Upgrade with Homebrew** (when the d4rkwyng/tap cask installed this copy; Tankard keeps running while brew replaces it, then offers to relaunch) or **Download**.
- **Download progress** in the install and upgrade sheet: "Downloading font-inter… 25.4 of 33.7 MB (75%)" with a bar, instead of sitting on "Fetching downloads" until the download is done (brew prints no progress when it isn't in a terminal). Tankard watches brew's downloads folder. A bottle's size comes from the manifest brew already fetched; for a cask, Tankard asks the cask's download server for the file size, with one HEAD request to the same URL brew downloads from. Without a size, the bytes so far and an indeterminate bar. Install, upgrade, reinstall, restore and adopt show it.
- **Welcome sheet** on first launch with a working Homebrew: an App Management card (Open System Settings, **Check**, Relaunch Tankard), an Adopt Apps card with the number of apps you installed yourself that Homebrew can manage (hidden when there are none), and a line about the background `brew update` and where to turn it off. Shown once, including once for people updating from 0.8.0; **Done** closes it for good.
- **Hide Dock icon when the window is closed** (Settings ▸ General). With every Tankard window closed, the Dock icon and the app menu go away and Tankard leaves ⌘-Tab; the menu-bar icon stays, and Open Tankard brings them back with the window. It is **on by default** when the menu-bar icon is on, so from 0.8.1 the Dock icon disappears when you close the window. To keep it, untick the option in Settings ▸ General (turning the menu-bar icon off also brings the Dock icon back).

### Changed
- **App Management covers every app change.** The macOS App Management explainer and the block detection now cover cask install (Discover, Brewfile, Health), adopt, reinstall, a restore's cask reinstall and auto-update, not just upgrade and uninstall. A block now reads **"macOS blocked changing an app"**, in the log and History, instead of the misleading "Homebrew couldn't write to its folders".
- After you grant the permission, **Relaunch Tankard** (macOS may apply the grant only to a newly started app) quits and reopens Tankard, which then offers **Run Again** for the blocked operation, with Cancel. It never runs by itself; Run Again goes through the usual confirmations. "Continue without relaunching" still retries in place.
- Auto-update notifies when macOS blocks a cask, saying to allow Tankard and relaunch.
- Font casks and other casks that install no app no longer get the App Management explainer when installed from Discover.
- **Settings ▸ Upgrades** is laid out in three sections, **When upgrading**, **Automatic updates** and **Vulnerability scan**, in one aligned column with notes that wrap instead of being cut off (German labels no longer run off the edge). **Keep the previous version** has an ⓘ button. The settings themselves are unchanged.
- Self-updating casks in the Installed list show a ⟳ symbol next to the name, with a tooltip, instead of an "Updates itself" line under it.
- **The per-app Updates menu says what Default does.** "Follow the setting" is now **Default (app updates itself)** or **Default (Homebrew updates it)**, depending on Settings ▸ Upgrades ▸ Include self-updating apps; the same in Adopt Apps and in the Installed list's symbol tooltip. The choice saved for each app is unchanged.
- **Menus reorganized** along Apple's menu bar guidelines. The View menu now holds only the tabs (Installed ⌘1, Discover ⌘2, Services ⌘3). **Refresh** (⌘R, unchanged) and **Clean Up…** moved from View to the **Homebrew** menu, which is grouped from the most used to the least: Refresh and Scan for Vulnerabilities; Health… and History…; Clean Up… and Remove Unused Dependencies…; Taps…, Adopt Apps… and Restore Points…; then Revert to Standard Homebrew… and Uninstall Homebrew… last (they were first).
- **Check Brewfile…** (was "Check a Brewfile…") and **Export Brewfile…** moved from the Homebrew menu to the **File** menu. With them the File menu is back, and with it **Close** (⌘W) and **Close All**; in 0.8.0 there was no File menu at all.
- The Help menu has **Tankard Help**, which opens the user guide on GitHub.
- The menu-bar icon's menu says **Upgrade All** and **Check Now** (title case, like other menu items).
- Refresh in the menu greys out while an upgrade runs, as the toolbar button already did; Clean Up… greys out whenever brew is busy, like Remove Unused Dependencies….

### For contributors
- `TANKARD_DEMO_SCAN=off` (demo only): no vulnerability scan at all, to show the Vulnerable filter before any scan.
- `TANKARD_MENU_DUMP=<file>` writes the main menu as a text outline (shortcuts, disabled items, separators) after `TANKARD_SNAPSHOT_DELAY`, for reviewing menus.

## [0.8.0]

### Added
- **Homebrew ▸ Adopt Apps…**: finds apps you installed by hand (in /Applications, one folder below it, and ~/Applications) that a Homebrew cask also installs, and hands the ones you tick to Homebrew with `brew install --cask --adopt <tap>/<name>`, through the queue with a live log, after a confirmation. brew downloads the cask and records it as installed; the app stays where it is. From then on Homebrew owns the app: `brew upgrade` replaces it with the cask's version, and uninstalling the cask, in Tankard or with `brew uninstall`, deletes the app. The confirmation says so.
- Adopt Apps groups the apps as Ready to adopt, Needs update first (brew adopts only the exact version the cask installs; update the app with its own updater and Scan Again), Can't adopt, and No cask. App Store apps, Apple's apps and apps Homebrew already manages aren't listed. Each match says how sure it is: the app's bundle id is one the cask names (sure), the vendor matches (likely), or only the name matches. Name-only matches are never ticked for you, and ticking one by hand brings a warning first; for a cask whose app updates itself, only a sure match is ticked.
- brew doesn't compare the download with the installed app for casks whose apps update themselves (`auto_updates`), so the confirmation lists those under "Adopted without a version check". The others are checked, and brew stops for an app whose download doesn't match.
- Adopt Apps doesn't offer casks that run an installer package (brew ignores `--adopt` for those and runs the installer again), apps in a suite folder, apps outside the cask's install location, disabled casks, apps with no version brew can compare, or symbolic links. A cask with two apps is adopted once. For Needs update first, the `brew install --cask --force` command that replaces the app is shown to copy, only for a sure match, and Tankard never runs it.
- **Who updates a self-updating app**, per cask: **Follow the setting** (as before), **App updates itself** (Tankard leaves its upgrades out of Upgrade all, the counts, notifications and auto-update; `brew upgrade` in Terminal can still upgrade it) or **Homebrew updates it** (every newer version is listed and upgraded, whatever "Include self-updating apps" says). In the detail pane of a cask that updates itself, and chosen at adoption (saved only for apps whose adopt succeeded). Uninstalling the cask through Tankard forgets the choice.
- **Install counts** in Discover's details: installs in the last 30, 90 and 365 days, from Homebrew's public analytics on formulae.brew.sh. Tankard downloads the bulk files for every package (about 13 MB together) once Discover's catalogue is ready, keeps them for a day and revalidates them with their ETag, so it never asks about a single package and the site doesn't learn which packages you look at. Nothing is downloaded in Intelbrew mode (the counts describe upstream Homebrew). The Installed details show the counts once Discover has loaded them, and Discover's search puts more-installed packages first among equally good matches.
- **Background `brew update`, on by default.** After the list is on screen, and from then on while Tankard runs, Tankard runs `brew update` at most once per check interval (Settings ▸ General ▸ Check every, 6 hours by default; any `brew update`, including one you run in Terminal, counts, and a longer `HOMEBREW_AUTO_UPDATE_SECS` wins), then re-reads the list so the upgrade counts are current. `brew update` updates Homebrew itself and its package lists (the taps and Homebrew's formula and cask data); it installs and upgrades none of your packages. It goes through the same queue as everything else, so it never runs beside another brew command, and the status bar shows "Checking for updates…" while it runs. A failure (offline) is logged to `~/Library/Logs/Tankard/upgrade.log`, not shown, and tried again at most once an hour. To turn it off, untick **Settings ▸ General ▸ Check for new versions in the background**, or set `HOMEBREW_NO_AUTO_UPDATE` (in the environment, your shell profile or brew.env): then Tankard doesn't run it, and Settings says where the variable is set.
- An upgrade, install or uninstall started while the background update runs waits for it, and its sheet says "Waiting for brew update to finish…".
- **Uninstall lists the dependencies nothing else would need** afterwards ("No longer needed by anything") with **Also remove these**, on by default. Only that package's own dependencies are listed (formulae installed as dependencies, not on request and not pinned); dependencies that were already unused before stay. Each listed one is checked again right before it is removed and kept if it has since been installed on request, pinned, or needed by something else; the log says why.
- Pinned packages can't be uninstalled silently: brew refuses a pinned package but still reports success, so the uninstall sheet says it is pinned and offers **Unpin and Uninstall**. A run whose output has brew's refusal is shown as failed.
- The Welcome screen mentions Adopt Apps.

### Changed
- **Faster loading**: the list appears as soon as `brew info` answers; sizes (and, with "Include self-updating apps" on, `brew outdated --greedy`) are read at the same time and fill in when they arrive.
- The macOS App Management explainer appears only for casks that install an app (or run an installer package), not for fonts and other casks that put nothing in /Applications.
- The command box in sheets wraps the whole command (up to 5 lines) instead of cutting it mid-word.

### Fixed
- Uninstalling a package no longer removes other unused dependencies across the Mac: brew 7 runs `brew autoremove` after every uninstall, although the confirmation said dependencies stay. Uninstall now runs with `HOMEBREW_NO_AUTOREMOVE=1` (shown in the command), and Homebrew ▸ Remove Unused Dependencies… is where autoremove runs.
- Uninstalling a pinned package said "Uninstall complete" while brew had refused and nothing changed.
- Status reads ran slower than they should: a brew or git process started while another read's output was open held that output open too, so quick reads (the git checks in every status read) waited for slow ones (about 650 ms instead of 20 ms).

### For contributors
- `Scripts/e2e.sh` runs scripted scenarios against the real app and the real brew (`TANKARD_E2E=1` with a step file in `TANKARD_SCRIPT`): welcome, formula, pinned, orphans, cask, security, settings, restore, adopt and background. Each run uses its own settings suite and state folder, and one run holds a machine-wide lock. It installs only small throwaway packages and removes them.
- `TANKARD_LOG_TIMING=1` prints launch milestones in milliseconds since process start.
- `Scripts/l10n.py compile` also writes `Localizable.stringsdict` for strings with plural forms, and the localization tests check it.

## [0.7.0]

### Added
- **Homebrew ▸ Taps…**: every tap from `brew tap-info --installed --json` with its remote, official or third-party, formula and cask counts, how many installed packages came from it, when it was last updated, and brew 7's trust. Click a tap, then **Show Installed**, to filter the Installed list to it (`tap:user/repo` in the search field).
- **Add a tap** (`user/repo`, optionally with a git URL), checked before anything runs. Third-party taps get a warning that they run their authors' code; `brew tap` then runs through the queue with a live log and lands in History.
- **Remove a tap** with `brew untap` (never `--force`), after a confirmation. Blocked, with the packages listed, while anything installed comes from it.
- **Trust / Untrust** a third-party tap (`brew trust --tap`, `brew untrust --tap`, Homebrew 7), after a confirmation.
- **Restore Points**: Tankard saves a restore point (your installed versions) before every upgrade and auto-update, and on **Save Now**. A restore point shows what changed since it was saved.
- **Roll back an upgrade** where Homebrew can: with **Keep the previous version after upgrades** on (Settings ▸ Upgrades, off by default), Restore removes the new version of a formula, links the old one and, with **Pin rolled-back formulae** (on by default), pins it so it isn't upgraded again straight away. Casks, versions brew has already cleaned up, keg-only and pinned formulae, HEAD builds and formulae other packages depend on can't be rolled back; Tankard marks them and shows the commands to do it by hand. Every restore is confirmed first and runs through the queue with a live log.
- Restore Points never uninstall a package down to nothing: Restore checks the Cellar again when you confirm, and once more right before each rollback's `brew uninstall`. If `brew cleanup` (run from Terminal, or brew's own periodic cleanup) removed the old version in the meantime, that package is left as it is, the other packages are still restored, and Tankard says which one was skipped and why.
- **Keep the previous version after upgrades** (Settings ▸ Upgrades) now covers every upgrade, install and reinstall Tankard runs, formulae and casks, by hand and by auto-update (`HOMEBREW_NO_INSTALL_CLEANUP=1`, shown in the command). Any of them can start brew's periodic cleanup, which removes the old versions of every formula, not only its own.
- The Brewfile restore plan's missing taps get an **Add Tap…** button (same confirmation) instead of a `brew tap` command to copy.
- **Localization**: Tankard follows the macOS language (System Settings ▸ General ▸ Language & Region, or per app) in German, French, Spanish, Japanese, Simplified Chinese, Portuguese (Brazil), Italian and Korean, besides English. The translations are machine translations and will read that way in places; corrections are welcome. Brew commands, package and tap names, and brew's own output stay as brew writes them.

### For contributors
- Every user-facing string lives in `Resources/Localizable.xcstrings`. `Scripts/l10n.py extract` adds new strings from the source, `Scripts/l10n.py compile` writes the `.lproj` files the app loads (the Command Line Tools can't compile a string catalog themselves), and a test fails if any string lacks a shipped language. `APP_LANG=de Scripts/layout-check.sh` runs the layout check in another language.

## [0.6.2]

### Fixed
- Long versions no longer lose their important part at the default window size: the Installed and Available columns are wider (the Source column gives up the room it didn't use), long versions are shortened in the middle rather than at the end, and hovering shows the full version.
- The Pin row in the details now wraps instead of cutting off "Keeps <version>; upgrades skip it".
- Discover descriptions wrap to two lines, with the full text on hover.
- The summary above the Installed list no longer cuts off when the More menu shows "2 vulnerable" or a scan is running: it drops its least important parts first ("1 newer", then the Intelbrew/Homebrew bottle split, then the upgrade detail), and hovering shows the full text.

## [0.6.1]

### Changed
- **ⓘ buttons** next to each setting in Settings (General, Upgrades, Automatic updates) show its explanation on click; the hover tooltips stay.
- **Scan Now** beside the vulnerability scan setting (Settings → Upgrades), and **Homebrew ▸ Scan for Vulnerabilities**, replace "Scan for Vulnerabilities Now" in the More menu.
- A running scan shows a spinner, "Scanning N formulae…", the elapsed time and **Stop** in the status bar and the menu-bar panel; afterwards "Scanned N · found M" (or a partial, stopped or timed-out note). Stop ends brew vulns; the 60-second limit still applies.

### Fixed
- After choosing a filter from the **More** menu (such as Has notes), the window could no longer be dragged by its toolbar until you switched to Discover and back. The More filters are now a standard pop-up menu, and dragging works.
- The toolbar's logo now moves the window when dragged, like the rest of the toolbar.
- Leaving the Installed tab clears a **More** filter (Has notes, Pinned…), so Installed comes back showing All.
- The About examples in the docs no longer name an old version.

## [0.6.0]

### Added
- **Deprecated and disabled packages** get a tag in the list and a box in the details with brew's date, reason and replacement, and an "Install <replacement>" button (the normal install flow). A **Deprecated** filter in the More menu. Formulae also show whether they're keg-only (with brew's reason) or not linked.
- **Homebrew ▸ Health…**: runs `brew doctor`, `brew config` and `brew missing` (read-only). Known doctor warnings get a plain-English title, an explanation and the command that fixes them, shown and never run; brew's text stays one click away. When brew says its warnings are for Homebrew maintainers, Tankard says so.
- **Homebrew ▸ History…**: every brew command Tankard runs (installs, upgrades, uninstalls, pins, services, clean up, auto-update) with its time, result and duration, filterable, with **Retry** on failures. Kept in Application Support, the last 500.
- **Homebrew ▸ Remove Unused Dependencies…**: shows what `brew autoremove --dry-run` would remove, and the `brew tab --installed-on-request` command that keeps one, before running `brew autoremove`.
- **Skip this version** (detail pane and right-click menu): Upgrade all, the menu-bar count and auto-update leave that exact version out; a manual Upgrade still works, and a newer version clears the skip.
- **Snooze automatic updates** for 1 day, 1 week or until turned back on, from Settings → Upgrades and the menu bar.
- **Bump rules** (Settings → Upgrades): automatically upgrade all versions, minor and patch only, or patch only. Packages that don't qualify are skipped and logged ("2.4 → 3.0: major version; upgrade by hand"); versions that can't be compared (dates, letters) upgrade automatically only under All versions. Safe mode is unchanged and still applies first.
- **Export Brewfile…** (Homebrew menu): saves `brew bundle dump` where you choose and shows how many taps, formulae and casks it holds. VS Code extensions and Mac App Store apps are left out.
- **Check a Brewfile…**: lists what a Brewfile needs that this Mac lacks, or says everything is installed. Its **restore plan** marks formulae that would compile and casks that ask for an administrator password (pkg installers), then either installs them one by one through Tankard's queue and log, or shows the `brew bundle install --no-upgrade` command to copy. Taps are shown as `brew tap` commands. Tankard never runs a shell or reads the Brewfile itself.
- Brewfile dump and check stop after 60 seconds with a message instead of hanging.

### Changed
- **Clearer errors**: when brew fails because another brew is running (its lock), there's no network, the disk is full or a folder isn't writable, Tankard says so in words above brew's own output.

## [0.5.0]

### Added
- **Automatic updates** (Settings → Upgrades, off by default): upgrade packages every day or every week at a chosen time, while Tankard is running, on AC power and after 10 minutes without input. A missed time runs once at the next chance. No helper or launch agent: the menu-bar icon keeps Tankard running.
- **Safe mode**, always on and spelled out in Settings: `brew update` first; bottles only (formulae whose upgrade or outdated dependencies would compile are skipped, and so are formulae whose upgrade would make brew upgrade or rebuild an installed dependent that has no bottle: those stay in Upgrades to do by hand, since turning brew's dependents check off could leave that dependent linked to a removed library); pinned packages skipped; casks whose app is running skipped unless "Don't quit running apps" is on, and an automatic run never quits an app; Tankard itself left to brew.
- **Auto-update log**: the last 20 runs with what was upgraded, skipped (and why) and what failed; a notification after each run that changed something; "Last auto-update: …" in the menu-bar menu.
- The menu-bar menu shows "Tankard 0.x available" when brew lists an upgrade for Tankard's cask.

### Changed
- **Settings are shorter.** The long explanations under each checkbox are now tooltips; only the OSV.dev privacy note and a one-line safe-mode summary stay visible.
- One timer runs both the update notifications (still off by default, a separate setting) and automatic updates.
- `tankard status --json` cask entries gain `appPaths` and `quitBundleIDs` (from `brew info`'s artifacts; schema version 1, added fields).
- The menu-bar menu lists at most 8 upgrades (was 12); "and N more…" opens Tankard on the Upgrades list. The menu-bar count shows "99+" above 99.

## [0.4.0]

### Added
- **Pin and Unpin** (`brew pin` / `brew unpin --formula|--cask <tap>/<name>`, through the queue) in the detail pane and the right-click menu, replacing v0.3's placeholder. Pinned packages get a "pinned" badge, a box in the detail pane with the exact command, and a **Pinned** filter. Upgrade all, the menu-bar count and upgrade notifications leave pinned packages out, and the status bar says so ("1 pinned upgrade not included (sqlite)"); a pinned package's own Upgrade button is disabled until it is unpinned.
- **Requested only** filter: packages you installed yourself that nothing installed needs (`brew leaves --installed-on-request`, plus casks). Pinned, Requested only, Vulnerable and Has notes are in a menu next to the segmented filter.
- **Depends on and Used by** in the detail pane, as links that select that package, from the `brew info` receipts Tankard already reads (no extra brew calls). Used by matches `brew uses --installed` exactly on both test Macs; Depends on matches `brew deps --installed` or lists a little more (linkage brew doesn't declare).
- **Dependency tree**: an expandable `brew deps --tree` in the detail pane, from the receipts' `declared_directly` entries in brew's order.
- **Services** tab (⌘3): `brew services list --json` with status, user, exit code and plist, and `brew services info --json` for the selected service (label, PID, logs, the command it runs). Start, Stop and Restart run through the queue with the exact command shown. Services that run as root (started with sudo) are never touched: Tankard shows the `sudo brew services …` command to run in Terminal, and turns brew's own "started as `root`" error into the same advice.
- **Homebrew menu**: **Revert to Standard Homebrew…** (Intelbrew mode only) and **Uninstall Homebrew…**. Each opens a sheet with every command it will run, needs the word typed ("revert", "uninstall"), and then opens Terminal with a `.command` script that lists the commands again and waits for Return. Revert follows Intelbrew's README: it removes the three `HOMEBREW_*` lines from the zsh and bash startup files (each backed up first; a symlinked file, as in a dotfiles repo, is edited at its real path; a bash file where removing a line would leave an empty `if` or loop body is left for you to edit, with a warning), points Homebrew/brew's origin back to upstream and runs `brew update`. Uninstall runs Homebrew's official uninstaller with `--path` set to the prefix Tankard shows, so on a Mac with both /usr/local and /opt/homebrew only that one is removed; the uninstaller asks once more. Neither runs inside the app.
- **Vulnerability scan** with Homebrew 7's `brew vulns`: vulnerable formulae get a ⚠ tag with the severity, the detail pane lists each advisory (linked to OSV.dev) with "fixed in", a Vulnerable filter, and "Upgrade vulnerable packages" through the normal upgrade path (pinned packages left out). Runs on demand (Scan for Vulnerabilities Now) and, if you turn on "Scan for vulnerabilities when refreshing" (off by default, because brew sends your installed formula names and versions to OSV.dev), after each refresh, cached for an hour. A scan that runs longer than a minute is stopped and shown as timed out; when brew couldn't check every formula, Tankard says "partial scan" and why. brew itself sends each formula's source repository and version to OSV.dev; casks aren't scanned.
- Optional **menu-bar notice for new vulnerabilities** (off by default).
- **Notes from brew** (caveats) in the detail pane, a "Has notes" filter, and a one-time "Post-install notes" sheet after an install or upgrade.
- **Size on disk**: a sortable Size column and the total in the summary strip, from `brew info --sizes`, measured in the background.
- **Include self-updating apps** setting (off by default): also lists casks that update themselves, as `brew outdated --greedy` does.
- **Don't quit running apps during upgrades** setting (off by default): cask upgrades run with `HOMEBREW_NO_UPGRADE_QUIT_CASKS=1`, shown in the command and included by Copy Upgrade Command.
- Settings → Upgrades for these options.

### Changed
- **System is the default theme** (it follows the Mac's light or dark setting); a theme you already chose is kept.
- The menu-bar icon is a pixel tankard (handle on the left, like the logo), with foam only when upgrades are waiting.
- **Clean Up** is in the View menu only; the toolbar trash button is gone (it read as "delete").
- The About panel's copyright line reads "© 2026 d4rkwyng".
- One rule for what "upgrade everything" means: Upgrade all, the menu-bar count, upgrade notifications and Upgrade vulnerable packages all leave pinned packages out. With "Include self-updating apps" on, those casks count as upgrades everywhere too, unless pinned.
- `tankard status --json` packages gain `directDependencies` (formulae; schema version 1, an added field).

### Fixed
- Choosing the Tankard or Dracula theme no longer moves the text around. The toolbar's Installed/Discover/Services labels and the filter labels used a different control, font size and segment widths in those themes (the filter labels moved by up to 113 points, the toolbar buttons by a few); every theme now uses the same control and sizes, and only the colours change.
- Switching from Tankard or Dracula back to Dark or Light no longer leaves some table rows in the old theme's colour, and a switch no longer makes the table drop and redraw its rows.
- Includes 0.3.1's fix for the launch crash in 0.3.0. The new Homebrew menu, the Services menu item and the Settings → Upgrades options follow the same rules, so they can't bring it back.

## [0.3.1]

### Fixed
- Tankard 0.3.0 could crash at launch (on about half of all launches, with a Dark, Light, Tankard or Dracula theme). The app's scene description re-ran in a loop when the menu-bar setting was written back unchanged, until it ran out of stack.

## [0.3.0]

### Added
- **Menu-bar icon**: a mug with the number of upgrades ready, and a menu with the list, Upgrade all, Open Tankard, Check now and Quit. On by default; Settings → General can hide it. With it on, closing the window keeps Tankard running.
- **Notifications for new upgrades** (off by default): when turned on, Tankard runs `brew update` in the background every few hours (6 by default) and shows a notification only when new upgrades appear. macOS asks for permission when you turn it on.
- **Open at login** setting (off by default).
- **Compile warnings**: upgrades with no bottle for your Mac are marked "No bottle: will compile from source" in orange, in the list and in the upgrade sheet before it starts, with "Skip packages that would compile". In Intelbrew mode they also say how long the formula took on the Intelbrew builder ("at least ~N min"), from Intelbrew's build-time data, fetched only when such a warning is shown and cached for a day.
- **Discover shows what compiles**: in Intelbrew mode, a "Has Intel bottle" filter (on by default, with a count) hides formulae that would compile; bottled formulae rank first; formulae without a bottle say "No bottle: compiles", warn in the detail pane (including dependencies that also compile), and ask before installing. Normal mode has the same marks, with the filter off by default.
- **Clean up**: shows what `brew cleanup` would remove and how much space it frees (from `brew cleanup -n`), plus the size of Homebrew's download cache, then runs `brew cleanup` with the live log.
- **Replace with bottle**: a package built from source whose version has a bottle for your Mac gets a "Bottle available" badge (or "Intelbrew bottle available") and a button that runs `brew reinstall --force-bottle`. A "Bottle available" filter has Replace all.
- **App Management help**: before Tankard first upgrades or removes an app, and whenever macOS blocks it, a short guide explains how to allow Tankard under Privacy & Security → App Management, with a button that opens the right page. After you allow it, Tankard retries once.
- **About Tankard** shows the version, links to the project and to Intelbrew, and the licence. Help menu: "Tankard on GitHub" and "Report an Issue…".
- **Right-click menus** on Installed rows (Upgrade, Replace with Bottle, Uninstall…, copy the name or command, open the homepage or release page, Show in Finder, show dependencies or what uses it), Discover rows (Install, copy, open the homepage) and the menu-bar list (Upgrade, Copy Name).
- **Dracula theme**, a fifth option in Settings → Appearance.

### Changed
- Brighter version columns in every theme, so installed and available versions are easier to read.
- Primary buttons (Upgrade, Install, Replace with bottle, Clean up, Done) are green in every theme. With nothing to upgrade, the Upgrade button reads "Up to date".
- Tankard theme: amber segmented pickers, striped rows and a purple column header.
- About shows "Version 0.3.0" without a build number.

### Fixed
- Switching theme no longer rebuilds the window: the list keeps its scroll position, column widths and selection.
- The finished upgrade sheet said "5 upgradeed"; it now says "5 upgraded".

## [0.2.0]

### Added
- **Discover**: search every formula and cask, see version, licence, dependencies and bottle availability, and install with the exact `brew install` command shown first.
- **Uninstall**, with a confirmation; blocked while other installed packages depend on it, and those packages are listed.
- **Themes** in Settings (⌘,): Dark (default), Light, System, and Tankard (purple and amber).
- **Welcome screen** when Homebrew isn't installed: recommends Intelbrew on Intel Macs and standard Homebrew on Apple silicon, and opens the installer in Terminal.
- **Mode-aware logos**: the Tankard mark normally, the Intelbrew mug when Intelbrew is detected (including the Dock icon).
- New app icon.

### Notes
- Discover's only network request is Homebrew's catalogue (formulae.brew.sh), fetched when you open Discover and cached for an hour. In Intelbrew mode it reads your local taps instead.

## [0.1.1]

### Changed
- App icon (it had none in 0.1.0).
- The logo now shows in the toolbar in every mode, and in the upgrade sheet header.
- Licence: BSD-2-Clause.

## [0.1.0]

First release.

### Added
- Installed list with a badge for how each package got there: bottle (Intelbrew or Homebrew), built from source, newer than the tap, or no bottle yet.
- Filters: All, Upgrades, From source, Newer. Search.
- Detail pane: versions, bottle tag, where it was poured from, and the exact upgrade command.
- Upgrades one package at a time with a live log, "Stop After Current" and "Stop Now".
- Intelbrew mode: detects the Intelbrew fork and shows fork status.
- Opens instantly from a cache; no telemetry; runs brew with a clean environment.
- `tankard status` command-line tool (table or JSON).

[Unreleased]: https://github.com/d4rkwyng/tankard/compare/v0.9.23...HEAD
[0.9.23]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.23
[0.9.22]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.22
[0.9.21]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.21
[0.9.20]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.20
[0.9.19]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.19
[0.9.18]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.18
[0.9.17]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.17
[0.9.16]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.16
[0.9.15]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.15
[0.9.14]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.14
[0.9.13]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.13
[0.9.12]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.12
[0.9.11]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.11
[0.9.10]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.10
[0.9.9]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.9
[0.9.7]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.7
[0.9.6]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.6
[0.9.5]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.5
[0.9.4]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.4
[0.9.3]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.3
[0.9.2]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.2
[0.9.1]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.1
[0.9.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.9.0
[0.8.10]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.10
[0.8.9]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.9
[0.8.8]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.8
[0.8.7]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.7
[0.8.6]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.6
[0.8.5]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.5
[0.8.4]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.4
[0.8.3]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.3
[0.8.2]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.2
[0.8.1]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.1
[0.8.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.8.0
[0.7.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.7.0
[0.6.2]: https://github.com/d4rkwyng/tankard/releases/tag/v0.6.2
[0.6.1]: https://github.com/d4rkwyng/tankard/releases/tag/v0.6.1
[0.6.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.6.0
[0.5.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.5.0
[0.4.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.4.0
[0.3.1]: https://github.com/d4rkwyng/tankard/releases/tag/v0.3.1
[0.3.0]: https://github.com/d4rkwyng/tankard/tree/v0.3.0
[0.2.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.2.0
[0.1.1]: https://github.com/d4rkwyng/tankard/releases/tag/v0.1.1
[0.1.0]: https://github.com/d4rkwyng/tankard/releases/tag/v0.1.0
