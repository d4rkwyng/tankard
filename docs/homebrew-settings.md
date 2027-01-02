# Homebrew settings and proxies

For people who set `HOMEBREW_*` variables or use a proxy. Everyone else can skip this page.
Back to [Tankard Help](usage.md).

**To see what applies on your Mac:** **Homebrew ▸ Health… ▸ Environment** lists each setting,
where it comes from, and whether brew gets it.

## Where to put a setting

| Place | What happens |
|---|---|
| Shell profile (`~/.zshrc` and similar) | Tankard reads plain `export NAME=value` lines and passes on the ones it allows (below). |
| `brew.env`, such as `~/.homebrew/brew.env` | brew reads it directly, and it wins over anything Tankard sets. Use it for settings Tankard doesn't pass on. |

If `XDG_CONFIG_HOME` is set, brew reads `$XDG_CONFIG_HOME/homebrew/brew.env` instead of
`~/.homebrew/brew.env`. Tankard follows it.

## What Tankard passes on from your shell profile

- **Passed on:** `HOMEBREW_NO_ANALYTICS`, `HOMEBREW_NO_INSECURE_REDIRECT`,
  `HOMEBREW_CURL_RETRIES`, `HOMEBREW_FORCE_BREWED_CURL`, `HOMEBREW_TEMP`,
  `HOMEBREW_FORBIDDEN_*`, and the cleanup and download settings. Packages in
  `HOMEBREW_NO_CLEANUP_FORMULAE` are also left out of **Also remove these** when you uninstall.
- **Partly:** `HOMEBREW_CASK_OPTS` keeps only `--require-sha` and `--language=…`.
- **Not passed on:** where brew lives (`HOMEBREW_PREFIX`), `HOMEBREW_CACHE` and `HOMEBREW_LOGS`,
  git remotes, mirrors (`*_DOMAIN`), tokens, output settings (color, verbose, debug), the
  greedy-upgrade switches, and any name Tankard doesn't know.

## brew.env settings that change how Tankard works

Health marks these with a warning. To undo one, remove its line from `brew.env`.

| Setting | Effect |
|---|---|
| `HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK` | Pauses automatic updates |
| `HOMEBREW_UPGRADE_GREEDY`, `HOMEBREW_UPGRADE_GREEDY_CASKS`, `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS` | Override **Include self-updating apps** |
| `SUDO_ASKPASS` | Tankard doesn't show its password dialog; steps that need the password must run in Terminal |
| `HOMEBREW_NO_AUTOREMOVE` turned off | Uninstall can remove extra packages; Tankard lists them first |
| `HOMEBREW_CASK_OPTS` with `--appdir` | Apps go elsewhere, so **Adopt** and **Replace with Homebrew's Version** don't start |
| `HOMEBREW_COLOR`, `HOMEBREW_VERBOSE`, `HOMEBREW_DEBUG` | Change the output Tankard reads |
| `HOMEBREW_CELLAR`, `HOMEBREW_CACHE`, `HOMEBREW_LOGS`, git remotes and mirrors | Change where brew works, or where it gets code from |

## Proxies

- **brew's downloads** use `http_proxy`, `https_proxy`, `all_proxy` and `no_proxy` from your
  shell profile or `brew.env`. Use the lower-case names: brew ignores `HTTP_PROXY` and
  `NO_PROXY`.
- **Tankard's own requests** use the proxy in **System Settings ▸ Network**.

After a change, click **Refresh**. You don't need to relaunch.

## Mirrors

Set `HOMEBREW_API_DOMAIN`, `HOMEBREW_BOTTLE_DOMAIN` or `HOMEBREW_ARTIFACT_DOMAIN` in `brew.env`.
brew uses them. Discover still reads formulae.brew.sh.

## Passwords and tokens

Tankard hides credentials in everything it shows or saves: proxy passwords, `user:token@` in
URLs, access tokens and authorization headers appear as `•••`. brew still gets the real value.
