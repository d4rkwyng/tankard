# Demo mode, screenshots and tests

[Back to architecture](../architecture.md).

**Never run a development build against your real Homebrew or settings.** Use demo mode with a
throwaway home. Release builds ignore the `TANKARD_*` switches below, so build from source.

## Demo mode

```sh
open -n --env TANKARD_DEMO=1 dist/Tankard.app
```

`TANKARD_DEMO=1` is an Intel Mac with Intelbrew. `TANKARD_DEMO=arm64` is standard Homebrew on Apple
silicon. brew is fake, settings are temporary, and nothing is downloaded.

**Works in any mode**

| Variable | Effect |
|---|---|
| `TANKARD_APPEARANCE=dark\|light\|system\|tankard\|dracula` | Theme for this run |
| `TANKARD_TAB=discover\|services` | Opens that tab |
| `TANKARD_SELECT=<name>` | Selects a package |
| `TANKARD_FILTER=upgrades\|source\|newer\|bottle\|pinned\|leaves\|vulnerable\|notes\|waiting` | Sets the filter |
| `TANKARD_SEARCH=<text>` | Types into the Installed search |
| `TANKARD_DISCOVER=<query>`, `TANKARD_DISCOVER_SELECT=<name>`, `TANKARD_DISCOVER_ALL=1` | Searches Discover, selects a result, turns **Has bottle** off |
| `TANKARD_SERVICE_SELECT=<name>`, `TANKARD_TREE=all` | Selects a service; opens the whole dependency tree |
| `TANKARD_MENUBAR=0` | Hides the menu-bar icon |
| `TANKARD_BREW=<path>` | Uses another brew |
| `TANKARD_UPDATE_FEED=<file.json>`, `TANKARD_UPDATE_CHECK=1` | Reads the update check from a file; checks at launch |

**Demo only: open a state**

| Variable | Shows |
|---|---|
| `TANKARD_DEMO_NOBREW=intel\|arm64\|otheraccount` | The welcome screen without Homebrew, or with one that another account owns |
| `TANKARD_DEMO_ONBOARDING=1\|check` | The first-launch sheet |
| `TANKARD_DEMO_UPGRADE=1\|plan`, `TANKARD_DEMO_PACE=0.5` | An upgrade running, or its plan; the log's speed |
| `TANKARD_DEMO_INSTALL=1`, `TANKARD_DEMO_INSTALL_CONFIRM=1` | An install, or its compile warning |
| `TANKARD_DEMO_UNINSTALL=<name>`, `TANKARD_DEMO_LEFTOVERS=1` | The uninstall sheet; with settings and data on |
| `TANKARD_DEMO_STORAGE=1\|remove\|open\|empty` | Storage |
| `TANKARD_DEMO_CLEANUP=1`, `TANKARD_DEMO_CLEANUP_RUN=1` | Clean Up; and runs it |
| `TANKARD_DEMO_REPLACE=1` | Replaces the selection with a bottle |
| `TANKARD_DEMO_APPMGMT=1\|fail\|relaunch\|resume` | The App Management sheet and its later steps |
| `TANKARD_DEMO_MANAGE=revert\|uninstall`, `TANKARD_DEMO_TYPED=<word>` | Those Homebrew menu sheets |
| `TANKARD_DEMO_SHEET=health\|history\|autoremove\|taps` | That sheet |
| `TANKARD_DEMO_TAP_SELECT`, `_ADD`, `_SHOW`, `_REMOVE` | A step in the Taps sheet |
| `TANKARD_DEMO_ADOPT=1\|confirm\|run\|replace` | Adopt Apps and its later steps |
| `TANKARD_DEMO_RESTORE=1\|confirm` | Restore Points; its confirmation |
| `TANKARD_DEMO_BREWFILE=export\|check\|plan` | A Brewfile step |
| `TANKARD_DEMO_PANEL=plan\|running\|finished\|failed\|notes` | The small upgrade window of the menu-bar icon |
| `TANKARD_DEMO_MENUBAR_SHOW=<package>\|upgrades\|vulnerable` | What a click in the menu-bar panel opens |

**Demo only: change the data**

| Variable | Effect |
|---|---|
| `TANKARD_DEMO_PINNED=a,b`, `TANKARD_DEMO_REPLACED=a,b` | Starts pinned; starts already replaced with a bottle |
| `TANKARD_DEMO_WAIT=<days>` | Every other upgrade waits |
| `TANKARD_DEMO_SCAN=1\|slow\|off`, `TANKARD_DEMO_VULN_NOTICE=1` | Vulnerability scan; menu-bar notice |
| `TANKARD_DEMO_BOTTLE_NOTICE=1`, `TANKARD_DEMO_NOTES=1` | "A bottle is available"; post-install notes |
| `TANKARD_DEMO_CRASH=1` | An app that crashed after its upgrade |
| `TANKARD_DEMO_AUTOUPDATE=1\|run` | Automatic updates on, with earlier runs; and runs one |
| `TANKARD_DEMO_RUNNING_APPS=1` | Chrome and Visual Studio Code count as open |
| `TANKARD_DEMO_FAIL=a,b`, `TANKARD_DEMO_DOWNLOAD=slow\|stall` | Those upgrades fail; a slow or stuck download |
| `TANKARD_DEMO_WHATSCHANGED=1` | Fetches made-up release notes at launch |
| `TANKARD_DEMO_PASSWORD=<cask>` | That cask needs a password. The dialog never appears. |
| `TANKARD_DEMO_ELECTRON=1` | Acts as a Mac Pro (Late 2013) |
| `TANKARD_DEMO_ROWS=<n>` | Adds n packages |
| `TANKARD_SELF_UPDATING=1`, `TANKARD_UPDATE_BREW=1` | Includes self-updating apps; acts as installed with Homebrew |

## Screenshots

| Variable | Effect |
|---|---|
| `TANKARD_SNAPSHOT=<file.png>` | Writes a 2x picture of the window and its sheet. No Screen Recording permission needed. |
| `TANKARD_SNAPSHOT_SIZE=1040x620`, `TANKARD_SNAPSHOT_ORIGIN=x,y` | Window size and position |
| `TANKARD_SNAPSHOT_DELAY=<s>`, `TANKARD_SNAPSHOT_QUIT=1` | Waits (default 4 s); quits afterwards |
| `TANKARD_SNAPSHOT_VIEW=menubar\|settings\|settings-upgrades\|about\|whatschanged` | That view instead of the window |
| `TANKARD_MENU_DUMP=<file.txt>` | Writes the menus as text |
| `TANKARD_SNAPSHOT_LAYOUT=1`, `TANKARD_LOG_FRAMES=1` | Prints layout; prints window moves |
| `TANKARD_SWITCH_APPEARANCE=<theme>@<s>`, `TANKARD_RESELECT=<name>@<s>` | Switches theme or selection later |

**On a display without Retina, the 2x picture is soft:** text in rows and sheets is drawn at 1x and
enlarged. For pictures people will see, use a HiDPI display or draw the layers at the output scale.

`Scripts/screenshots.sh OUT_DIR` takes the standard set.

## Tests

| Command | What it checks |
|---|---|
| `Scripts/test.sh` | Unit tests, with fake brew and captured output |
| `Scripts/verify.sh` | Everything to run on a clean, committed tree before pushing |
| `Scripts/layout-check.sh`, `Scripts/theme-geometry-check.sh` | A theme change moves nothing. Need a logged-in session. |
| `Scripts/launch-check.sh [APP]` | The real app launches and quits several times without a crash |
| `Scripts/e2e.sh SCENARIO...` | Drives the app against real brew with throwaway packages. `--list` shows the scenarios. |
| `Scripts/e2e-selfupdate.sh --old OLD.app --new NEW.app --out DIR` | Tankard upgrading itself, on a throwaway tap |

- **Fixtures** in `Tests/TankardCoreTests/Fixtures/` are real brew output, except `synthetic-*`. Demo
  mode's copies must stay byte-identical; a test checks.
- **`launch-check.sh` uses live settings and the real Homebrew**, so it runs only in GitHub Actions, in
  a VM, or with `--allow-host`.
- **Keep `#expect` expressions simple.** Swift 6.1's type checker times out on long ones.
- **Checks with real brew** are off unless you set their variable, such as
  `TANKARD_REAL_CANCEL_CASK=font-inter` or `TANKARD_REAL_ENV=1`.

**CI** (`.github/workflows/tests.yml`) runs on pull requests and on pushes to main that change more
than docs. `test` runs the unit tests. `release-config` builds the universal app and launches it. It
doesn't run `Scripts/l10n.py check`; `verify.sh` does.
