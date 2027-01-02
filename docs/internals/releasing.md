# Signing a release

[Back to architecture](../architecture.md).

## Steps

1. Set the version in `Sources/TankardCore/Version.swift` and add its `CHANGELOG.md` section.
   Merge, and wait for green CI.
2. **Build a candidate**, before any tag:

   ```sh
   gh workflow run release.yml -f candidate_sha=<full sha on main> -f version=X.Y.Z
   ```

   It signs and notarizes `Tankard.zip` as a workflow artifact, with no tag and no release.
3. **Test that zip** in VMs. See [checks](#checks).
4. **Tag the same commit** `vX.Y.Z`. The workflow builds it again and makes a draft release.
5. **Check the draft's zip**: those are the bytes that ship.
6. **Publish** with `Scripts/publish-release.sh X.Y.Z`.
7. Update the version and sha256 in the [Homebrew tap](https://github.com/d4rkwyng/homebrew-tap).
8. Update the README, Tankard Help and gettankard.com if a feature or label changed.

**The changelog date must be today** in Boise, or publishing stops. Fix the date on main; never
re-tag or rebuild for it. The script can override it with a written reason.

## What `Scripts/release.sh` does

It builds universal, signs the password helper and then the app (hardened runtime, secure
timestamp), notarizes, staples, checks with `spctl`, launches the app five times, and zips it. It
fails unless Apple's answer is Accepted. Apple's log is kept as `dist/notary-log.json`, or as the
`notary-<tag>` artifact on GitHub.

| Option | Effect |
|---|---|
| `--dry-run` | Prints the steps |
| `--host-arch` | This Mac's architecture only |
| `--skip-notarize` | Stops after signing |
| `--skip-launch-check` | Needed on a normal Mac. Then check the zip in a VM. |

No entitlements are needed: brew is a child process, which the hardened runtime doesn't restrict.

**To sign on your own Mac,** keep the notary credentials in the keychain first:

```sh
xcrun notarytool store-credentials tankard
```

**On GitHub,** the workflow needs these repository secrets. None are stored in the repository.

| Secret | Value |
|---|---|
| `CERT_P12_BASE64` | The exported Developer ID Application certificate and key, in base64 |
| `CERT_P12_PASSWORD` | Its password |
| `NOTARY_APPLE_ID` | Apple ID |
| `NOTARY_TEAM_ID` | Team ID |
| `NOTARY_PASSWORD` | App-specific password from appleid.apple.com |

## Checks

- **A real launch** of the notarized zip on the oldest and newest macOS you can, with Gatekeeper on.
  0.3.0 crashed at launch, and every local build missed it.
- **Self-update:** after publishing, install the previous release in a clean VM and let Tankard update
  itself to the new one. A signed build ignores the test hooks, so no script can drive this.
  `Scripts/e2e-selfupdate.sh` tests the same steps with two local builds.
- **The newest Homebrew:** run the `Scripts/e2e.sh` scenarios with it. Before 0.9.23 they caught a
  change in Homebrew 7.0.23 that hid download progress.
- **Tailscale:** if upgrades changed, do the
  [remote check](remote-safe-upgrades.md#which-apps-connectioncritical).

## Release notes

They come from the version's `CHANGELOG.md` section (`Scripts/changelog-section.sh X.Y.Z`). A tag
without one fails before anything is signed.
