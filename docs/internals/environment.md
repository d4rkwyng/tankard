# Environment and Intelbrew detection

[Back to architecture](../architecture.md). The user's view is in
[Homebrew settings and proxies](../homebrew-settings.md).

## What brew gets

An app started from the Dock has no `PATH` to brew and no `HOMEBREW_*` settings. So `BrewClient`
builds brew's environment from scratch:

| Variable | Value |
|---|---|
| `HOME`, `USER`, `LOGNAME`, `TMPDIR` | From the process |
| `LANG`, `PATH` | `en_US.UTF-8`; brew's own `bin` and `sbin`, then `/usr/bin:/bin` |
| `HOMEBREW_NO_AUTO_UPDATE`, `HOMEBREW_NO_ENV_HINTS`, `HOMEBREW_NO_COLOR` | `1` (auto-update stays available to `brew update`) |
| `HOMEBREW_NO_INSTALL_FROM_API`, `HOMEBREW_CORE_GIT_REMOTE` | Intelbrew mode only |
| `HOMEBREW_BREW_GIT_REMOTE` | Intelbrew mode, and only if the user set it. `brew update` moves Homebrew's own origin to this value, so Tankard never adds it. |
| Allowed `HOMEBREW_*` settings, proxies, `XDG_CONFIG_HOME` | From the process, else from the shell startup files |
| Color, verbose, debug and greedy switches | Never passed |

`EnvironmentPolicy` holds the allow list and the reason for each denied name; Health shows both.
A name on neither list is ignored.

**brew.env wins over everything.** `bin/brew` exports it on top of what Tankard passes, and no
command-line flag undoes that. So Tankard reads the same files brew does and warns
(`brewEnvConflict`). In order: `/etc/homebrew/brew.env`, `<prefix>/etc/homebrew/brew.env`, then
the user file. The first two can move the user file with `HOMEBREW_XDG_CONFIG_HOME`, unless
`XDG_CONFIG_HOME` is set.

**Booleans follow brew.** For most settings `0`, `false`, `no`, `off` and `nil` mean off. For
`boolean: :set` ones, any value means on, so `HOMEBREW_VERBOSE=0` is on.

**`HOMEBREW_CASK_OPTS`** is filtered to `--require-sha` and `--language=`. The `--*dir` options
would move apps, which Adopt and the App Management check rely on.

**A foreign `SUDO_ASKPASS` in brew.env** would receive the password Tankard says its own dialog is
asking for. For steps that may use sudo, Tankard then sets `HOMEBREW_NO_SUDO=1`, or doesn't run
them. It reads brew.env again right before the step. Automatic updates skip those casks.

**Proxies.** Tankard passes the eight names `bin/brew` keeps. It drops `HTTP_PROXY` and
`NO_PROXY`, as brew does. Tankard's own requests use the system's proxy settings instead.

## Masking credentials

`CredentialMask` is the only rule table. It covers user info in URLs, token parameters,
credential headers, `curl -u`, GitHub and GitLab tokens, and `*_TOKEN=`-style assignments.

- It applies where text is written or shown, never to what runs.
- Older files are masked in memory when read, and cleaned at the next save. Loading never writes:
  that could replace a newer file from another process.
- A History entry with a masked argument can't be retried.
- After Quit Anyway, `/usr/bin/sed` keeps masking brew's output into `upgrade.log`. A test runs the
  Swift and sed rules over the same lines.

## Finding brew

`/opt/homebrew/bin/brew` and `/usr/local/bin/brew`, this Mac's own first. The hardware decides, not
Rosetta. The CLI also takes `--brew` and `$TANKARD_BREW`. The prefix decides the bottle type:
`/opt/homebrew` is arm64, anything else x86_64.

## Detecting Intelbrew

Either is enough:

1. homebrew/core's `remote.origin.url` is the fork. Read with git, without starting brew.
2. `HOMEBREW_CORE_GIT_REMOTE` names the fork, in brew.env, the process or a shell startup file.
   This finds a Mac that's set up but has no core tap yet.

Startup files are parsed, not run: only single `NAME=value` lines count, and values that need the
shell are skipped. zsh and bash files are read in the order the shells use.
