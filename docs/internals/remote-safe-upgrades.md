# Remote-safe upgrades and open apps

[Back to architecture](../architecture.md).

Upgrading Tailscale over Tailscale can lock you out: brew quits the app first and asks for the
password second, on a screen you can't reach.

## Detecting a remote session

`RemoteSessionProbe` reads `netstat` for connections to ports 22 (SSH) and 5900 (Screen Sharing).
It runs only when a plan or run is built.

| | A click in Tankard | An automatic run |
|---|---|---|
| Screen Sharing | remote | remote |
| Plain SSH | ignored when Tankard runs in the desktop session: SSH gives a shell, not the screen | remote |
| Can't tell | not remote | skipped, "couldn't check for remote sessions" |

**It doesn't see** SSH on another port, or tools with their own ports (AnyDesk, Parsec, Tailscale
SSH). The app list below covers those tools.

## Which apps (`ConnectionCritical`)

| Class | Apps | While remote |
|---|---|---|
| A | Tailscale, AnyDesk, Parsec | Left out of Upgrade All. On its own, runs with `--no-quit`, so the password is asked while you're still connected. |
| B | Apps whose upgrade stops a service: most VPNs, TeamViewer, RustDesk and others, plus the user's list | Only **Upgrade when at this Mac** |

- `--no-quit` is passed only in the console user's own desktop session. Over plain SSH it made the
  installer fail in a test, so class A counts as B there.
- The app still restarts briefly with `--no-quit`. Don't write "stays connected".
- Postponed upgrades are offered only when Tankard comes forward at this Mac, and always ask.
- After a run, `ReopenWatch` opens a connection app that was open before and isn't now.

**Before a release that touches upgrades:** upgrade tailscale-app once from another device, over a
remote session. Test VMs have no tailnet.

## What to do with an open app

`OpenAppPolicy` is the per-app choice. It goes before **Don't quit running apps during upgrades**,
which is what Default means.

| Choice | An upgrade you start | An automatic run |
|---|---|---|
| Quit it | brew quits the app | waits until it is closed |
| Leave it open | runs with `HOMEBREW_NO_UPGRADE_QUIT_CASKS=1` | upgrades it while open |
| Skip it | Upgrade All leaves it out while open; by itself it upgrades as the setting says | waits until it is closed |

- Skip is checked in the plan and again right before the app's step.
- **Leave it open** isn't offered for apps that watch the keyboard. Casks that name nothing to quit
  only offer Default and Skip.

## Apps still running the old version

brew can succeed while the open app keeps its old code. `StaleRunningApp` compares the running
version (`lsappinfo`) with the one on disk, and checks system extensions. Unknown is never shown as
stale, or as clean. **Restart** uses the normal quit, never force. Connection apps get no Restart
button while someone is connected.

## Apps that watch the keyboard

Replacing one while it runs left a Mac's keyboard unusable. For apps on the `InputHookApps` list,
Tankard asks the app to quit, waits 15 s, upgrades it, and leaves it closed. If it can't confirm
the app is closed, it holds the upgrade.
