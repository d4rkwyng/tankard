# Sudo password dialog

[Back to architecture](../architecture.md).

brew runs `sudo -A` when `SUDO_ASKPASS` is set. Tankard points it at its own helper,
`Contents/Helpers/TankardPassword.app` (`Sources/tankard-askpass`). sudo runs the helper as the
user and reads the password from its output.

It's a separate small signed program so the code that touches a password stays easy to review.
Never log the password, store it, or pass it through anything but that pipe.

## Which commands get it

Cask installs, upgrades, reinstalls, adopts and uninstalls, and a restore's cask steps
(`AdminPassword.mayNeedSudo`). Never formulae, `brew update`, cleanup, taps, services or reads.
Automatic updates get `HOMEBREW_NO_SUDO=1` instead.

## Who may ask (`AskpassGate`)

The helper checks this before it draws anything:

1. Its parent is exactly `/usr/bin/sudo`.
2. Tankard, from the same bundle, is among sudo's ancestors.
3. In a signed release, that Tankard has a valid signature from the same team.
4. An ancestor is a brew process Tankard started for this step, named in a private ticket file.

Otherwise it refuses without showing a window. These are kernel facts, not names a program could
choose.

**What this can't stop:** brew's folder is writable by the user, so a program already running as
the user could replace brew itself. The same is true in Terminal.

## Asking once

- brew resets sudo's timestamp first, so each brew command asks once.
- Two or more such casks run as one `brew upgrade --cask a b c`, after the other upgrades. A
  started group isn't stopped partway. Afterwards Tankard runs `sudo -k`.
- Casks that get a [previous-version copy](apps.md#put-an-apps-previous-version-back) run alone,
  because the copy is made between steps. So do casks whose **If it's open** choice differs from the
  setting, because brew takes one answer for the whole command.

## Behavior worth knowing

- **Cancel, 5 minutes, screen lock, or sudo going away** ends the step as cancelled.
- **Focus:** a background helper can't take focus on macOS 14 and later, so Tankard finds it and
  yields activation to it.
- **Context:** `HOMEBREW_TANKARD_ASKPASS_CONTEXT` carries the command to show. It has a `HOMEBREW_`
  name because brew drops unknown variables.
- **After Tankard upgrades itself**, nothing on disk vouches for the running copy and the gate
  refuses, correctly. So Tankard's own cask goes last, and steps that need a password wait for a
  relaunch.
- **A refusal is never read from brew's output**, which a formula could print. It comes from the
  ticket.
