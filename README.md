# Mac Leds

macOS menu bar monitor for CPU, memory, disk, network and temperatures, with one-click fan boost, RAM cleanup and disk cleanup.

- [Install](#install)
- [Build and test locally](#build-and-test-locally)
- [Release](#release)
- [How it works](#how-it-works)
- [License](#license)

## Install

### Requirements

- macOS 14 or later, Apple Silicon (verified on an M3 Pro, macOS 27.2)
- An admin password, once, for the fan and RAM helper

### Steps

1. Download `Mac-Leds-<version>.zip` from [Releases](https://github.com/stvn-foss/mac-leds/releases/latest) and unzip it.
2. Move `Mac Leds.app` to `/Applications` (needed for Launch at login).
3. Open it. The icon appears in the menu bar; there is no Dock icon.
4. Settings → General → **Install Helper…**, then enter your admin password. This enables fan modes and automatic RAM cleanup.
5. Optional: Settings → General → **Launch at login**.

### Verify

- The menu bar shows CPU, memory, network and temperature.
- The dropdown's fan control switches between Auto, Boost and Max.
- Settings → General shows the helper as **Running**.

### Update

Replace the app in `/Applications`, open it, then click Settings → General → **Update Helper…** if the helper shows **Outdated**.

### Uninstall

1. Settings → General → **Uninstall Helper** (returns fans to firmware control).
2. Quit Leds and delete `/Applications/Mac Leds.app`.

### Troubleshoot

| Symptom | Fix |
|---|---|
| Fan buttons disabled | Install the helper (Settings → General) |
| "Fans are in manual mode, set by another app" | Another fan tool (e.g. Macs Fan Control) holds the override; quit it or set it to Auto |
| Helper shows **Outdated** | Click **Update Helper…** |
| Trash size shows "via Finder" | Expected without Full Disk Access; cleaning still works after macOS asks once for Finder automation |
| Helper log | `/var/log/stvn.foss.leds.helper.log` |
| Remove the helper by hand | `sudo launchctl bootout system/stvn.foss.leds.helper && sudo rm /Library/LaunchDaemons/stvn.foss.leds.helper.plist /Library/PrivilegedHelperTools/stvn.foss.leds.helper` |

## Build and test locally

### Prerequisites

- macOS 14+
- Command Line Tools with Swift 6+ (`xcode-select --install`). Full Xcode is not needed.

### Build and run

```bash
scripts/bundle.sh
```

```bash
open "dist/Mac Leds.app"
```

`dist/Mac Leds.app` is ad-hoc signed: it runs on the Mac that built it, and Gatekeeper blocks it elsewhere. After a rebuild, click **Update Helper…** so the installed helper matches.

### Test

| Command | What it runs | Touches this Mac | Needs |
|---|---|---|---|
| `scripts/test.sh` | `Tests/LedsCoreTests` via `swift test` (Swift Testing) | No | Nothing more; headless |
| `scripts/uitest.sh` | `Tests/LedsUITests`: UI test, then self-test, on a fake system | No | A logged-in GUI session |
| `scripts/uitest.sh --real` | Same steps on this Mac | Yes, restored afterwards | Helper installed, Leds quit |
| `scripts/coverage.sh [paths…]` | `scripts/test.sh` with coverage, llvm-cov report | No | Default path `Sources/LedsCore` |

```bash
scripts/test.sh
```

```bash
scripts/uitest.sh
```

- **`test.sh`** covers all of LedsCore (helper protocol and engine, SMC and HID decoding through fakes, samplers, preferences, cleanup, fan and memory controllers, AppModel automation) and runs the LedsHelper daemon on a scratch socket. Extra arguments go to `swift test`, e.g. `scripts/test.sh --filter helperDaemon`.
- **`uitest.sh`** opens the real dropdown and Settings window and presses their controls through the accessibility tree, then runs the self-test (fan modes, Free up RAM, automation, launch at login). By default it uses `--fake-system`: simulated helper and fans, recorded AppleScript, in-memory login items, scratch settings and a scratch cleanup folder.
- **`--real`** drives the installed helper and real fans (Boost, Max, then back to Auto), Free up RAM and your login item, and restores each one. Disk cleanup still targets the scratch folder.
- Both scripts exit non-zero if any step fails.

Hardware probe (fans, temperature groups, every sensor):

```bash
swift run LedsHelper probe
```

### Project layout

| Path | Contents |
|---|---|
| `Sources/LedsCore` | Samplers, SMC/HID, helper protocol and client, cleanup, `AppModel` |
| `Sources/LedsUI` | SwiftUI views and scenes shared by the app and the UI-test runner |
| `Sources/Leds` | App entry point |
| `Sources/LedsHelper` | Root daemon for fan writes, purge and process stats |
| `Tests/LedsCoreTests` | Unit and integration tests (`swift test`) |
| `Tests/LedsUITests` | UI-test and self-test runner (an app, run by `uitest.sh`) |
| `Tests/LedsTestSupport` | `FakeSystem`, linked by the tests only, never by the shipped app |

### Troubleshoot

| Symptom | Fix |
|---|---|
| `plugin for module 'TestingMacros' not found` | Run `scripts/test.sh`, not plain `swift test`: the script passes the plugin path that SwiftPM drops on incremental builds |
| `no such module 'Testing'` | Swift older than 6; update the Command Line Tools |
| `uitest.sh` steps fail on presses | Run it from a logged-in desktop session, not over SSH |
| `uitest.sh --real` fan steps fail | Install the helper and quit any other fan tool |

## Release

Developer ID signature, notarization and stapling, so the app opens on any Mac, published as a GitHub release. Not for the Mac App Store: Leds is unsandboxed by design (SMC writes, root helper).

The version lives in [VERSION](VERSION) at the repo root. `scripts/bundle.sh` reads it; never edit the script to bump.

### Prerequisites

- Membership of the Apple Developer team `C9MWYPX772`.
- A **Developer ID Application** certificate with its private key in the login keychain. Only the Account Holder can create one (Xcode → Settings → Accounts → Manage Certificates); others import the exported `.p12`. Check:
  ```bash
  security find-identity -v -p codesigning | grep "Developer ID Application"
  ```
- An app-specific password for your Apple ID (account.apple.com → Sign-In and Security).
- `gh` signed in with permission to push tags and create releases.
- Notary credentials stored once per machine:
  ```bash
  xcrun notarytool store-credentials leds-notary --apple-id <apple-id> --team-id C9MWYPX772 --password <app-specific-password>
  ```

### Steps

Releases are immutable: a published tag name can never be reused, even after deleting the release. Tag only the merged commit, and only after the build passes Verify.

1. Bump the version on a branch and open a PR (semver: new user-facing feature → minor, fixes only → patch):
   ```bash
   git checkout -b release/<version> && echo <version> > VERSION && git commit -am "Bump version to <version>" && git push -u origin release/<version>
   ```
   ```bash
   gh pr create -B master -t "Release <version>"
   ```
2. After review, merge the PR and build from the merge commit:
   ```bash
   git checkout master && git pull
   ```
3. Run the tests:
   ```bash
   scripts/test.sh
   ```
4. Build, sign, notarize and staple (usually 1–5 minutes):
   ```bash
   SIGN_ID="Developer ID Application: SUPREMETECH COMPANY LIMITED (C9MWYPX772)" NOTARY_PROFILE=leds-notary scripts/bundle.sh
   ```
   Output: `dist/Mac Leds.app` and `dist/Mac-Leds-<version>.zip`, the file to publish.
5. Run every check in [Verify](#verify-1), then open the app and confirm the About tab shows `<version>`.
6. Tag the merge commit and push the tag:
   ```bash
   git tag -a v<version> -m "Mac Leds <version>" && git push origin v<version>
   ```
7. Publish the release with the zip, changes since the last tag and the zip's SHA-256 (`shasum -a 256 dist/Mac-Leds-<version>.zip`):
   ```bash
   gh release create v<version> dist/Mac-Leds-<version>.zip --verify-tag -t "Mac Leds <version>" --notes-file <notes.md>
   ```
   `git log --oneline v<previous>..v<version>` lists the changes.

| Variable | Effect |
|---|---|
| `SIGN_ID` | Unset: ad-hoc. Set: Developer ID with Hardened Runtime and secure timestamp |
| `NOTARY_PROFILE` | Notarize, staple and re-zip. Requires `SIGN_ID` |
| `VERSION` | Bundle version and zip name for one build. Default: the `VERSION` file |
| `CONFIG` | Swift build configuration. Default `release` |

### Verify

```bash
spctl -a -vvv -t exec "dist/Mac Leds.app"
```

```bash
xcrun stapler validate "dist/Mac Leds.app"
```

```bash
defaults read "$PWD/dist/Mac Leds.app/Contents/Info" CFBundleShortVersionString
```

Expect `accepted`, `source=Notarized Developer ID`, a validated ticket, and the version from `VERSION`. After publishing, `gh release download v<version>` and compare its SHA-256 with the one in the notes.

### Troubleshoot

| Symptom | Fix |
|---|---|
| `no identity found` / `ambiguous` from codesign | `SIGN_ID` must match `security find-identity` exactly, or pass the SHA-1 hash |
| Keychain prompt for every signature | Click **Always Allow**, or run `security unlock-keychain` first |
| Notarization `Invalid` | `xcrun notarytool log <submission-id> --keychain-profile leds-notary` lists the failing binaries |
| `HTTP 401` from notarytool | Wrong team ID or revoked password; redo step 1 |
| `GH013 … creations being restricted` on tag push | The tag name belonged to a deleted release and is blocked for good; bump to the next patch version and start again at step 1 |
| `GH013 … Cannot update this protected ref` | Tags cannot be moved; never tag before the PR is merged |
| `spctl` says `rejected` | Ticket not stapled or bundle edited after signing; rebuild with the script |
| Trash cleanup fails only when signed | `codesign -d --entitlements - "dist/Mac Leds.app"` must show `com.apple.security.automation.apple-events` |

The script signs inside-out without `--deep`: `LedsHelper` as `stvn.foss.leds.helper`, then the app with [Resources/Leds.entitlements](Resources/Leds.entitlements).

## How it works

### Metrics

| Area | Source | Notes |
|---|---|---|
| CPU | `host_processor_info` tick deltas | Total, user/system, per-core, load average |
| Memory | `host_statistics64` | Used = App + Wired + Compressed (as Activity Monitor); pressure from `kern.memorystatus_vm_pressure_level` |
| Disk | `volumeAvailableCapacityForImportantUsage`, `IOBlockStorageDriver` | Free space matches Finder (includes purgeable) |
| Network | `IFMIB_IFDATA`, `en*` interfaces | 64-bit counters |
| Temperatures | SMC (`Tp*`/`Te*` CPU, `Tg*` GPU) and IOHID (SoC, NAND, battery) | Groups verified under load on M3 Pro |
| Fans | SMC `F*Ac/Mn/Mx/Tg/Md`, `Ftst` | Writes go through the helper |

### Privileged helper

Installs `/Library/PrivilegedHelperTools/stvn.foss.leds.helper` and `/Library/LaunchDaemons/stvn.foss.leds.helper.plist`.

- **Socket:** `/var/run/stvn.foss.leds.helper.sock`, mode `0600`, owned by the installing user; the peer UID is checked on every connection.
- **Commands:** only `PING`, `FAN_SET <id> <rpm>`, `FAN_AUTO <id>`, `FAN_AUTO_ALL`, `PURGE` and `PROCS` (read-only per-process CPU, memory and disk, so Top consumers includes other users' processes).
- **Limits:** RPM clamped to the firmware min/max; fans with unreadable limits are refused; up to 8 connections (more get `ERR busy`); one `PURGE` at a time.
- **Fan safety:** Auto, quitting Leds or uninstalling the helper returns fans to firmware control. If Leds stops checking in for 45 s while fans are forced, the daemon restores Auto, and it rearms that watchdog after its own restart.
- **Without the helper:** Free up RAM still works through a one-off admin prompt; fan modes and automatic RAM cleanup stay off.

### Cleanup

| Action | What it does |
|---|---|
| Free up RAM | Runs `/usr/sbin/purge` (drops inactive file cache); reports the real gain in free memory |
| App caches | Contents of `~/Library/Caches`; protected or in-use items are skipped and counted |
| Logs | Contents of `~/Library/Logs` |
| Temporary files | Items in `$TMPDIR` unmodified for 3 days (default) |
| Developer caches | Xcode DerivedData, CoreSimulator caches, `~/.npm/_cacache` |
| pnpm | Runs `pnpm store prune` (see below) |
| Trash | Emptied through Finder (direct reads need Full Disk Access) |

- **Minimum age:** Settings → Cleanup → **Leave recent items alone** sets none, 3 days, 1 week, 2 weeks or 1 month per category, for manual and automatic cleanup. Age is the newest modification inside an item, so yesterday's DerivedData stays. Docker, pnpm and Trash have no age.
- **pnpm** is listed when its CLI is found in `~/Library/pnpm`, `~/.local/share/pnpm`, `~/.volta/bin`, `/opt/homebrew/bin`, `/usr/local/bin` or an nvm Node's `bin` folder (newest first, which covers corepack and `npm i -g pnpm`). Before pnpm 11.28.9, `pnpm store prune` removes every store file no project hard-links. On APFS pnpm clones files into projects (copy-on-write) instead, so those versions also remove packages that projects still use: the projects keep working and the next install downloads again. For them the size shown counts only the blocks those files do not share with a clone, which is what removing them frees; prune also clears the store's `index/` entries for removed packages, its `tmp/` folder and pnpm's metadata cache, which are not counted. From 11.28.9 prune keeps every package a project's lockfile uses, read from pnpm's own records, and removes more (the global virtual store, cached clones, stale downloads), so the size shows as Unknown. After a clean the freed figure is the change in the volume's free space, for every version.
- **Symbolic links** are deleted, never followed.
- **Automatic disk cleanup** runs at most every 6 h when free space drops below the threshold, and never empties the Trash.

## License

Source-available under the [PolyForm Shield License 1.0.0](LICENSE), not OSI-approved open source.

- Allowed: personal use and internal use within an organization.
- Not allowed without written permission: building a competing product, or redistributing the app (modified or not).
- Commercial license or redistribution: foss@supremetech.vn.

The name, icon and logo are covered by the [trademark policy](TRADEMARKS.md).
