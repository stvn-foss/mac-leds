# Leds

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

```bash
./scripts/bundle.sh
```

Produces `dist/Leds.app` (ad-hoc signed).

### Developer ID signing and notarization

Gatekeeper-clean build for distribution. One-time setup: a Developer ID Application certificate in the login keychain, then store notary credentials:

```bash
xcrun notarytool store-credentials leds-notary --apple-id <apple-id> --team-id C9MWYPX772 --password <app-specific-password>
```

```bash
SIGN_ID="Developer ID Application: SUPREMETECH COMPANY LIMITED (C9MWYPX772)" NOTARY_PROFILE=leds-notary VERSION=1.0.0 ./scripts/bundle.sh
```

Signs with Hardened Runtime, notarizes, staples, and writes `dist/Leds-<version>.zip`. Omit `NOTARY_PROFILE` to sign only. Verify with `spctl -a -vvv -t exec dist/Leds.app` (`source=Notarized Developer ID`). On rejection: `xcrun notarytool log <submission-id> --keychain-profile leds-notary`. Copy it to `/Applications` before enabling "Launch at login".

```bash
open dist/Leds.app
```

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
| Temporary files | Items in `$TMPDIR` older than 3 days |
| Developer caches | Xcode DerivedData, CoreSimulator caches, `~/.npm/_cacache` |
| Trash | Emptied through Finder (macOS blocks direct reads of `~/.Trash` without Full Disk Access) |

Symbolic links are deleted, never followed. Automatic disk cleanup runs at most once every 6 h when free space drops below the configured threshold and never includes Trash.

## Verify

```bash
swift run LedsChecks
```

309 checks: everything in LedsCore (helper protocol and engine, SMC and HID decoding through injected fakes, fans, samplers, preferences, cleanup, the helper client, fan and memory controllers, and AppModel automation against an in-process fake helper), plus the LedsHelper daemon run as a child process on a scratch socket. None of them touch the installed helper, your settings, login items or the Trash.

`scripts/coverage.sh [paths…]` runs the checks with coverage and prints an llvm-cov report (default: `Sources/LedsCore`).

End-to-end self-test of the app's own action paths (needs the helper installed; quit the running Leds first). It runs fan Boost/Max/Auto against the real fans, Free up RAM, automatic RAM cleanup, automatic disk cleanup against a scratch folder, and launch-at-login register/restore, then puts your settings back:

```bash
mkdir -p /tmp/leds-scratch/Library/Caches/demo && head -c 100000 /dev/zero > /tmp/leds-scratch/Library/Caches/demo/blob && LEDS_CLEANUP_ROOT=/tmp/leds-scratch dist/Leds.app/Contents/MacOS/Leds --selftest
```

UI interaction test: shows the real dropdown and Settings views and presses their controls through the app's own accessibility tree (the interface VoiceOver uses): fan Auto/Boost/Max, Free up RAM, Clean disk with a category unticked, the Settings tab bar, and the Disk usage, Launch at login and auto-disk toggles. It restores every setting it flips:

```bash
LEDS_CLEANUP_ROOT=/tmp/leds-scratch dist/Leds.app/Contents/MacOS/Leds --uitest
```

`scripts/uitest.sh` seeds a scratch cleanup folder and runs `--uitest safe`, which also visits every Settings tab, the fan and custom-speed controls without the helper, and the automatic memory and per-category disk toggles. Safe mode skips the launch-at-login toggle, and Free up RAM when the helper is absent (admin prompt). With the helper installed, the fan steps still force Boost/Max on the real fans before restoring Auto.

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
