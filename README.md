# Mac Leds

macOS menu bar monitor for CPU, memory, disk, network and temperature sensors, with quick actions for fan boost, RAM cleanup and disk cleanup.

| Area | Source | Notes |
|---|---|---|
| CPU | `host_processor_info` tick deltas | Total, user/system, per-core, load average |
| Memory | `host_statistics64` | Used = App + Wired + Compressed (Activity Monitor's definition); pressure from `kern.memorystatus_vm_pressure_level` |
| Disk | `volumeAvailableCapacityForImportantUsage`, `IOBlockStorageDriver` stats | Free space matches Finder (includes purgeable) |
| Network | `IFMIB_IFDATA` sysctl, `en*` interfaces | 64-bit counters; `getifaddrs`/`NET_RT_IFLIST2` truncate to 32 bits |
| Temperatures | SMC (`Tp*`/`Te*` CPU, `Tg*` GPU) + IOHID (SoC die, NAND, battery) | Groups verified under load on M3 Pro |
| Fans | SMC `F*Ac/Mn/Mx/Tg/Md`, `Ftst` | Writes go through the root helper |

## Prerequisites

- macOS 14+ (built and verified on macOS 27.2, Apple M3 Pro)
- Xcode Command Line Tools (`xcode-select --install`); full Xcode not required

## Build

### Local build (ad-hoc signed)

```bash
./scripts/bundle.sh
```

Produces `dist/Mac Leds.app`. Runs on the machine that built it; Gatekeeper blocks it on other Macs. Copy it to `/Applications` before enabling "Launch at login".

```bash
open "dist/Mac Leds.app"
```

### Signed and notarized build (distribution)

Signs with Developer ID, notarizes with Apple and staples the ticket, so the app opens on any Mac without a Gatekeeper warning. Not for the Mac App Store: Leds is unsandboxed by design (SMC writes, root helper).

#### Prerequisites

- Membership of the Apple Developer team `C9MWYPX772`.
- **Developer ID Application** certificate with its private key in the login keychain. Only the team's Account Holder can create one (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application). Others import the `.p12` exported by whoever holds it. Check:
  ```bash
  security find-identity -v -p codesigning | grep "Developer ID Application"
  ```
- An app-specific password for your Apple ID (account.apple.com → Sign-In and Security → App-Specific Passwords).
- No App ID or provisioning profile is needed: Leds uses no profile-gated entitlement. The App ID `stvn.foss.leds` is registered only to reserve the identifier.

#### Steps

1. Store notary credentials in the keychain (once per machine):
   ```bash
   xcrun notarytool store-credentials leds-notary --apple-id <apple-id> --team-id C9MWYPX772 --password <app-specific-password>
   ```
2. Build, sign, notarize and staple:
   ```bash
   SIGN_ID="Developer ID Application: SUPREMETECH COMPANY LIMITED (C9MWYPX772)" NOTARY_PROFILE=leds-notary VERSION=1.0.0 ./scripts/bundle.sh
   ```
   Notarization usually takes 1–5 minutes. Output: `dist/Mac Leds.app` and `dist/Mac-Leds-<version>.zip`, the file to distribute.

| Variable | Effect |
|---|---|
| `SIGN_ID` | Unset: ad-hoc. Set: Developer ID signature with Hardened Runtime and secure timestamp |
| `NOTARY_PROFILE` | Set: notarize, staple, re-zip. Requires `SIGN_ID` |
| `VERSION` | `CFBundleShortVersionString` / `CFBundleVersion` and the zip name. Default `1.0.0` |
| `CONFIG` | Swift build configuration. Default `release` |

The script signs inside-out without `--deep`: `LedsHelper` first as `stvn.foss.leds.helper`, then the app with [Resources/Leds.entitlements](Resources/Leds.entitlements) (Apple Events, so Hardened Runtime still lets Leds ask Finder to empty the Trash).

#### Verify

```bash
spctl -a -vvv -t exec "dist/Mac Leds.app"
```

Expect `accepted` and `source=Notarized Developer ID`. Also:

```bash
xcrun stapler validate "dist/Mac Leds.app"
```

#### Troubleshoot

| Symptom | Fix |
|---|---|
| `no identity found` / `ambiguous` from codesign | `SIGN_ID` must match `security find-identity` output exactly, or pass the SHA-1 hash |
| Keychain prompt for every signature | Click **Always Allow**, or run `security unlock-keychain` first on a headless machine |
| Notarization `Invalid` | `xcrun notarytool log <submission-id> --keychain-profile leds-notary` lists the failing binaries |
| `HTTP 401` from notarytool | App-specific password revoked or wrong team ID; rerun step 1 |
| `spctl` says `rejected` after notarizing | Ticket not stapled or app modified after signing; rebuild with the script, do not edit the bundle afterwards |
| Trash cleanup fails only in signed builds | Entitlements not applied; `codesign -d --entitlements - "dist/Mac Leds.app"` must show `com.apple.security.automation.apple-events` |

## Privileged helper

Fan control and automatic RAM cleanup need root. Settings → General → **Install Helper…** asks for an admin password once and installs:

- `/Library/PrivilegedHelperTools/stvn.foss.leds.helper` (the bundled `LedsHelper`)
- `/Library/LaunchDaemons/stvn.foss.leds.helper.plist`

The daemon listens on `/var/run/stvn.foss.leds.helper.sock` (mode `0600`, owned by the installing user), checks the peer UID per connection, and accepts only `PING`, `FAN_SET <id> <rpm>`, `FAN_AUTO <id>`, `FAN_AUTO_ALL`, `PURGE`, `PROCS`. `PROCS` returns every process's CPU time, memory footprint and disk bytes as one JSON line, so the app can include other users' processes (WindowServer, kernel_task) in Top consumers; it is read-only and takes no arguments. RPM is clamped to the firmware min/max; a fan whose min/max cannot be read is refused. Connections are served concurrently (up to 8; more get `ERR busy`), so `PING` answers during a slow fan set or purge, and only one `PURGE` runs at a time.

Fan safety:

- Choosing **Auto**, quitting Leds, or uninstalling the helper returns fans to firmware control.
- If Leds stops checking in for 45 s while a manual mode is active (crash, force quit), the daemon restores automatic control.
- If the daemon itself restarts while fans it forced are still forced, it rearms that watchdog from a marker next to its socket.

Without the helper, **Free up RAM** still works from the dropdown via a one-off admin prompt; fan modes and automatic RAM cleanup stay disabled.

## Cleanup behavior

| Action | What it does |
|---|---|
| Free up RAM | Runs `/usr/sbin/purge`: drops inactive file cache. App memory is not touched; the result reports the actual increase in free memory |
| App caches | Deletes the contents of `~/Library/Caches` (protected or in-use items are skipped and counted) |
| Logs | Contents of `~/Library/Logs` |
| Temporary files | Items in `$TMPDIR` unmodified for 3 days (the default; see below) |
| Developer caches | Xcode DerivedData, CoreSimulator caches, `~/.npm/_cacache` |
| Trash | Emptied through Finder (macOS blocks direct reads of `~/.Trash` without Full Disk Access) |

Settings → Cleanup → **Leave recent items alone** sets a minimum age per category (none, 3 days, 1 week, 2 weeks or 1 month) that manual and automatic cleanup both follow; sizes shown count only what is old enough. Age is the last modification of an item or of anything inside it, so a DerivedData folder built yesterday stays while one untouched for a month goes. Files that are written once and then only read (Xcode device support) age even while in use. Docker and Trash take no age.

Symbolic links are deleted, never followed. Automatic disk cleanup runs at most once every 6 h when free space drops below the configured threshold and never includes Trash.

## Verify

Tests live in `Tests/` and need only the Command Line Tools (Swift 6+), not Xcode.

| Command | Runs | Needs |
|---|---|---|
| `scripts/test.sh` | `Tests/LedsCoreTests` through `swift test` (Swift Testing) | Nothing else; headless, CI-safe |
| `scripts/uitest.sh [--real]` | `Tests/LedsUITests`: `--uitest`, then `--selftest`; fake system unless `--real` | A logged-in GUI session |

```bash
scripts/test.sh
```

All of LedsCore (helper protocol and engine, SMC and HID decoding through injected fakes, fans, samplers, preferences, cleanup, the helper client, fan and memory controllers, and AppModel automation against an in-process fake helper), plus the LedsHelper daemon run as a child process on a scratch socket. None of them touch the installed helper, your settings, login items or the Trash. Extra arguments go to `swift test`, e.g. `scripts/test.sh --filter helperDaemon`.

`scripts/test.sh` passes the toolchain's Swift Testing plugin folder to the compiler: without it SwiftPM's default build system loses the `TestingMacros` plugin on incremental builds. Plain `swift test` works only on a clean `.build`.

`scripts/coverage.sh [paths…]` runs the tests with coverage and prints an llvm-cov report (default: `Sources/LedsCore`).

```bash
scripts/uitest.sh
```

`LedsUITests` hosts the app's real dropdown and Settings scenes (from the `LedsUI` library) and presses their controls through its own accessibility tree (the interface VoiceOver uses): fan Auto/Boost/Max, Free up RAM, Clean disk with a category unticked, every Settings tab, and the toggles. It restores every setting it flips. `--selftest` then drives the same model calls the controls make (fan modes, Free up RAM, automation, launch at login). By default the script runs both with `--fake-system` (simulated helper and fans, recorded AppleScript, in-memory login items, scratch settings) and a seeded scratch cleanup folder, so nothing on the Mac changes. It exits 1 if any step failed. The runner, `FakeSystem` and the rest of the test code are not part of the shipped `Mac Leds.app`.

`scripts/uitest.sh --real` runs the same steps against this Mac: the installed helper, the real fans (Boost/Max, then back to Auto), Free up RAM, and your login item and settings, which it restores. Quit the running Leds first. Disk cleanup still uses the scratch folder.

```bash
swift run LedsHelper probe
```

Dumps fans, temperature groups and every sensor.

## Troubleshoot

| Symptom | Fix |
|---|---|
| Fan buttons disabled | Install the helper (Settings → General) |
| "Fans are in manual mode, set by another app" | Another fan tool (e.g. Macs Fan Control) holds the SMC override; quit it or set it to Auto before using Leds' fan modes |
| Helper status "Outdated" | Click **Update Helper…** after rebuilding |
| Trash size shows "via Finder" | Expected without Full Disk Access; cleaning still works and macOS asks once for Finder automation permission |
| Helper logs | `/var/log/stvn.foss.leds.helper.log` |
| Remove helper manually | `sudo launchctl bootout system/stvn.foss.leds.helper && sudo rm /Library/LaunchDaemons/stvn.foss.leds.helper.plist /Library/PrivilegedHelperTools/stvn.foss.leds.helper` |

## License

Leds is **source-available** under the [PolyForm Shield License 1.0.0](LICENSE). It is not OSI-approved open source.

- Allowed: personal use, and internal use within an organization.
- Not allowed without written permission: building a competing product, or redistributing the app (modified or not).
- Commercial license or redistribution: foss@supremetech.vn.

The name, icon and logo are covered by the [trademark policy](TRADEMARKS.md).
