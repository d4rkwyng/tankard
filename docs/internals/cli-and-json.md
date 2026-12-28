# Command-line tool and JSON output

[Back to architecture](../architecture.md).

`swift build -c release` builds `.build/release/tankard`. It isn't part of Tankard.app or the cask.

```
tankard status [--json] [--filter upgrades|source|newer|nobottle|casks]
               [--remote] [--timings] [--brew PATH]
```

| Option | What it does |
|---|---|
| `--json` | Prints the report below |
| `--filter` | Narrows the table, or `packages` in the JSON. The summary still counts everything. |
| `--remote` | Asks GitHub for the brew fork's newest tag. Otherwise it's as of your last `brew update`. |
| `--timings` | Adds how long each part took |
| `--brew PATH` | Uses this brew. `$TANKARD_BREW` is the default. |

Exit codes: 0 success, 1 brew missing or failed, 2 wrong usage.

```
NAME              INSTALLED   CURRENT     STATUS            NOTES
ca-certificates   2026-11-05  2026-11-05  Homebrew bottle   dep
curl-impersonate  2.3.2       2.3.2       Intelbrew bottle
python@3.15       3.15.2      3.15.2      Intelbrew bottle
vim               9.2.1355    9.2.1355    unbottled
xz                5.8.4       5.8.4       Intelbrew bottle  dep
zstd              1.5.7_1     1.5.7_1     Homebrew bottle   dep

20 installed · 19 bottled · 1 unbottled · 0 newer · 0 upgrades (0 with bottles)
```

The CLI doesn't know about waiting versions: it shows every upgrade.

## JSON, schema version 1

`schemaVersion` changes with a breaking change. Within a version, fields are only added. Keys are
sorted, and optional fields are **left out** when there's no value. Decode it with
`StatusReport.jsonDecoder()`.

```jsonc
{
  "schemaVersion": 1,
  "generatedAt": "2026-11-16T21:30:00Z",          // ISO 8601
  "host": {
    "brewPath": "/usr/local/bin/brew", "prefix": "/usr/local", "repository": "/usr/local/Homebrew",
    "bottleTag": "sonoma",                         // optional: unknown macOS has none
    "platform": { "arch": "x86_64", "macOSVersion": "14", "cellar": "/usr/local/Cellar" }
  },
  "intelbrew": {
    "detected": true,
    "reasons": ["homebrew/core origin is https://github.com/d4rkwyng/intelbrew-core"],
    "env":   { "HOMEBREW_NO_INSTALL_FROM_API": "1", "HOMEBREW_CORE_GIT_REMOTE": "…", "HOMEBREW_BREW_GIT_REMOTE": "…" },
    "found": { "HOMEBREW_CORE_GIT_REMOTE": { "value": "…", "source": "~/.zshenv" } }  // only the 3 Intelbrew keys
  },
  "fork": {
    "coreTapPath": "…/homebrew-core", "coreOrigin": "…", "coreBranch": "main", "coreIsFork": true,
    "brewRepository": "/usr/local/Homebrew", "brewOrigin": "…", "brewIsFork": true,
    "brewVersion": "7.0.14", "brewTag": "7.0.14",
    "brewNewestTag": "7.0.14", "brewNewestTagSource": "local",   // or "remote"
    "brewAtNewestTag": true                                       // optional: needs brewTag and brewNewestTag
  },
  "summary": {
    "installed": 20, "formulae": 20, "casks": 0,
    "bottled": 19, "intelbrewBottled": 13, "source": 1, "newer": 0, "noBottle": 0,
    "upgrades": 0, "upgradesWithBottle": 0, "upgradesFromSource": 0, "caskUpgrades": 0,
    "requested": 3, "dependencies": 17
  },
  "packages": [
    {
      "id": "formula:homebrew/core/xz",            // stable key: kind + tap + name
      "kind": "formula",                           // formula | cask
      "name": "xz", "fullName": "xz", "tap": "homebrew/core", "desc": "…",
      "status": "bottle",                          // bottle | source | newer | noBottle | cask
      "statusLabel": "Intelbrew bottle",           // bottle | Intelbrew bottle | Homebrew bottle | unbottled | newer | no bottle | cask
      "installedVersion": "5.8.4", "installedVersions": ["5.8.4"], "currentVersion": "5.8.4",
      "requested": false, "pinned": false, "kegOnly": false, "deprecated": false, "disabled": false,
      "upgradeAvailable": false,
      "pouredFromBottle": true,                    // formulae only
      "currentHasBottle": true,                    // formulae only
      "bottleTag": "sonoma",                       // formulae with a pourable bottle
      "bottleOrigin": "intelbrew",                 // intelbrew | homebrew | other; only when installed == current
      "bottleURL": "https://github.com/…/xz-5.8.4.sonoma.bottle.tar.gz",  // formulae with a pourable bottle
      "installedAt": "2026-11-14T10:31:21Z",       // when brew recorded it
      "upgradeHasBottle": true,                    // formulae with an upgrade only
      "autoUpdates": true,                         // casks only
      "dependencies": ["lz4"],                     // formulae it needs (receipt runtime deps; casks: depends_on formulae)
      "currentDependencies": ["lz4"],              // formulae: the tap's current declared dependencies (the new version's, when outdated)
      "github": { "owner": "tukaani-project", "name": "xz", "tag": "v5.8.4" },  // when it downloads from GitHub
      "caskDependencies": [],                      // casks only: depends_on casks
      "caveats": "…"                               // brew's caveats, when there are any
    }
  ],
  "timingsMs": { "detect": 13, "info": 623, "git": 26, "total": 637 },   // Intel VM, 20 formulae
  "warnings": []
}
```

- Formula versions include the `_N` revision.
- `bottleOrigin` is set only when the installed version is the current one, because receipts don't
  record which bottle was poured.
- `diskBytes`, `vulnerabilities` and `selfUpdatingUpgrade` are the app's own and never appear here.
