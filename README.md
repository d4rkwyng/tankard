<p align="center"><img src="docs/images/tankard-logo.png" alt="Tankard logo: a pixel-art amber tankard" width="128" height="128"></p>

# Tankard

<p>
<a href="https://github.com/d4rkwyng/tankard/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/d4rkwyng/tankard?label=release"></a>
<a href="https://github.com/d4rkwyng/homebrew-tap/blob/main/Casks/tankard.rb"><img alt="Homebrew cask: d4rkwyng/tap/tankard" src="https://img.shields.io/badge/brew-d4rkwyng%2Ftap%2Ftankard-orange"></a>
<img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-blue">
<img alt="Universal: Intel and Apple silicon" src="https://img.shields.io/badge/universal-Intel%20%2B%20Apple%20silicon-lightgrey">
<img alt="Signed and notarized" src="https://img.shields.io/badge/signed-notarized-brightgreen">
<a href="LICENSE"><img alt="License: BSD-2-Clause" src="https://img.shields.io/github/license/d4rkwyng/tankard"></a>
</p>

A native macOS app for Homebrew: what you have installed, how it got there and what's
ready to upgrade, with brew run for you when you click. On a Mac with
[Intelbrew](https://github.com/d4rkwyng/intelbrew) (Homebrew with prebuilt Intel bottles),
it shows whose bottle each package came from.

<img src="docs/images/screenshot.png" alt="Tankard in its Tankard theme: the Installed list with bottle, installed-without-a-bottle and cask badges, upgrades ready, a vulnerable openssl@3, self-updating apps marked with a circular arrow, the filter bar and the details for cmake: an upgrade ready, with a What's Changed link" width="1040">

## Features

- **Installed**: every formula and cask, badged by how it got there, with the brew command for each action.
- **Upgrades**, all or only the ones you pick, with a live log, Stop, Retry, and a warning before anything compiles from source.
- **Before you upgrade**: **What's Changed** shows the release notes of packages from GitHub, and **Wait before upgrading** can hold new versions for up to 14 days (off by default).
- **Open apps**: the plan names the apps an upgrade will close. For each app you can choose what happens if it's open: quit it, leave it open or skip it. If an old version is still running afterwards, Tankard offers **Restart**. Apps your remote connection runs on, such as Tailscale, stay out of Upgrade All while someone is using this Mac over Screen Sharing.
- **Discover**: browse the 50 most installed packages, or search and install any formula or cask, bottles first, with a warning when a package conflicts with one you have or doesn't support this Mac.
- **Adopt Apps**: hand apps you installed yourself over to Homebrew.
- **Uninstall and Reinstall** (one package or several), **Pin, Skip Version, Clean Up, Replace with Bottle**, services and taps (including Homebrew 7 trust). Uninstalling an app can also remove its settings and data.
- **Restore points** before every upgrade. With **Keep the previous version after upgrades** on, you can go back to the older version of a formula and of most apps. If an app crashes within a day of its upgrade, Tankard tells you.
- **Storage**: what your packages, apps, downloads and kept versions take up on disk.
- **Automatic updates**, if you want them (off by default), with a time to stop and a summary afterwards.
- **Vulnerabilities** from `brew vulns`, Health, History and Brewfiles.
- **Casks that need your password** upgrade together at the end, with one dialog; the password is never stored.
- **Menu-bar icon** with the upgrade count, and optional notifications.
- Five themes, and nine languages (all but English machine-translated).

Everything in detail: [Tankard Help](docs/usage.md), also **Help ▸ Tankard Help** in the app.

## Install

**No Homebrew yet?** Download [`Tankard.zip`](https://github.com/d4rkwyng/tankard/releases/latest), unzip it, move
Tankard.app to Applications and open it. Tankard helps you install Homebrew first.

**With Homebrew:**

```sh
brew trust --tap d4rkwyng/tap      # once: Homebrew 7 asks you to trust a third-party tap
brew install --cask d4rkwyng/tap/tankard
```

Or use `Tankard.zip` as above. [Releases](https://github.com/d4rkwyng/tankard/releases) are signed and notarized.

**Requires Homebrew 7.0.13 or newer.** Uninstall asks `brew uninstall --dry-run` first (it shows what else Homebrew would remove), and that option arrived in 7.0.13. On an older Homebrew, Uninstall does not start and the window offers **Update Homebrew**.

## What Tankard changes, and privacy

- On its own, Tankard only reads (`brew info`, `outdated`, and `vulns` if you opt in to scans on refresh) and runs `brew update`. Packages change only when you click, or with automatic updates on. Every button shows the brew command it runs.
- Passwords for cask installers go straight to sudo and are never stored.
- No telemetry, no account. [What Tankard runs](docs/usage.md#what-tankard-runs) · [Privacy and network](docs/usage.md#privacy-and-network)

## Build from source

`Scripts/test.sh` runs the tests; `Scripts/bundle-app.sh --universal` builds `dist/Tankard.app` (Swift 6, Command Line Tools). More in [architecture.md](docs/architecture.md) and [CHANGELOG.md](CHANGELOG.md).

Write-up: [Intelbrew and Tankard](https://mindtricks.io/blog/20261117-intelbrew-tankard).

## How Tankard is built

Tankard is built with a combination of AI models, under d4rkwyng's direction, with review and tests before release.

## License

BSD-2-Clause, like Homebrew and Intelbrew; see [LICENSE](LICENSE). Dracula theme colors by
[Dracula Theme](https://draculatheme.com), MIT license. Tankard is an independent app, not
affiliated with or endorsed by the [Homebrew](https://brew.sh) project (© Homebrew
contributors, BSD-2-Clause).
