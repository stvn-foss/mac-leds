# Resource profile — Mac Leds 1.1.1 (2026-12-21)

## Method

- Target: the installed `/Applications/Mac Leds.app` (pid 1221), which had been running for 40 h at the default 5 s refresh interval, with the popover closed.
- Sampling: every 15 s for 15 min, recording RSS, CPU, threads, file descriptors (`lsof`) and footprint (`footprint`). The sampler script is not in the repo.
- Point checks: `leaks`, `vmmap --summary`, `top` idle wakeups, cumulative CPU time (`ps -o time`).

## Findings

| Metric | App | Helper `stvn.foss.leds.helper` | Stale helper `com.leds.helper` |
|---|---|---|---|
| Footprint / RSS | 35 MB → 35 MB (peak 129 MB) | 7.7 MB, flat | 4.5 MB, flat |
| Leaks | 0 | n/a (root) | n/a |
| File descriptors | 49 → 49 | n/a | n/a |
| Threads | 7–8 | 3 | 2–3 |
| Cumulative CPU over the 40 h before profiling | 44 s (0.03 %) | 0.6 s | **240 s** |
| CPU during the 17 min profile | +4.6 s (0.45 %) | +0.03 s | **+17.5 s (1.7 %)** |
| Idle wakeups (`top` IDLEW, a cumulative counter) | 1,410 → 1,534 in about 17 min (~0.1/s) | not measured as a delta | not measured as a delta |

Over 15 min, nothing grows: memory, fds and threads stay flat. There is no leak or unbounded growth (the four `History` buffers are capped at 60 samples).

The `com.leds.helper` column is a pre-rename development build that exists only on the profiling machine; it is not a product issue and the app does not need to handle it. Remove it by hand on that machine.

Issues worth acting on:

1. **Correction: wakeups are not a problem.** An earlier version of this report read the cumulative `IDLEW` counter as a per-interval count and claimed ~150 wakeups/s. The real rate is ~0.1/s.
2. **Peak footprint is 129 MB, against a 35 MB steady state.** Memory is released afterwards, but the spike, likely from a disk-cleanup scan or a Settings/popover render (unverified), is 3.7× the baseline.

## Improvement plan

| # | Change | Expected gain | Effort | Door |
|---|---|---|---|---|
| 2 | Done: `DropdownContent` mounts the popover only while it is open. The closed popover, not the menu bar label, was the main redraw cost | 59 → 21 ms CPU per tick (benchmark below) | M | Two-way |
| 3 | Tried and reverted. The 50 % tolerance rested on the misread wakeup counter and allowed ticks up to 2.5 s late | None | S | Two-way |
| 4 | Pause the process sampler (and helper `PROCS` calls) on `NSWorkspace.screensDidSleep` and lid closed; resume on wake | Saves 0 CPU while the screen is off | S | Two-way |
| 5 | Done in 69c0c9b: background process reads every 30 s instead of 10 s while the popover is closed (every tick while open) | About 3× fewer proc_pidinfo sweeps of all PIDs | S | Two-way |
| 6 | Find the source of the 129 MB peak: run `MallocStackLogging=1` plus `memgraph` during a disk scan or Settings open, then stream `DiskCleaner` sizes instead of collecting them | Peak ≤ 60 MB | M | Two-way |
| 7 | Soak test in CI or locally: run the self-test (`scripts/uitest.sh`) for 1 h on a fake system at a 1 s interval, and assert that footprint and fd deltas stay under thresholds (e.g. +5 MB, +0 fds) | Catches regressions before release | M | Two-way |
| 8 | `HelperSocket` client: reuse one persistent connection instead of connect-per-call for `FANS`/`PROCS` at 1 s refresh | Fewer syscalls and helper dispatches | M | Two-way (protocol change; version gate) |

Remaining order: 4 → 6 → 7. Item 8 was dropped: connect plus PING takes 0.12 ms.

## When to change the plan

- If users mostly run a 1 s refresh, items 5 and 8 move ahead of 6.

## Follow-up: 2026-12-22, build c76eef7

- After the popover was opened and closed, no HID reads appeared in a 40 s sample. The previous build still did them with the popover closed.
- CPU with no sampler attached: 2.05 s in 120 s (1.7 %), then 0.99 s in 60 s (1.65 %). Builds before the fix measured 1.9–2.1 %, so the gain is small.
- `sample` counts wall time, including waits on the kernel and helper. Its per-source milliseconds are not CPU time.

### Closed-dropdown benchmark

Release build, fake helper and fans, 1 s interval, hidden window, alternating 11 s runs in one process:

| Dropdown content | CPU per tick |
|---|---|
| Mounted while hidden (old behaviour) | 55.2 ms, 62.7 ms |
| Unmounted while hidden (new behaviour) | 20.3 ms, 22.4 ms |

This hosts the content in a test window. The real menu bar panel still needs a manual check, because macOS draws the status item in another process and ignores synthetic clicks.

### Installed app, build ad125cc

Popover opened and closed first, then left closed, at the 5 s interval. No sampler attached during the CPU runs.

| Metric | c76eef7 (before) | ad125cc (after) |
|---|---|---|
| CPU over 60 s | 1.02 s (1.7 %) | 0.51 s (0.85 %) |
| Main thread share | ~0.66 s | ~0.15 s |
| Popover views in a 15 s sample | present | none |

Footprint read 126 MB just after the popover was used and 34 MB within a minute, held for the next 50 s; 72 MB of graphics memory was then listed as reclaimable. `leaks` reports 0. The app had been up under 3 minutes, so a long-run check is still open: the previous build read 69 MB after 80 minutes.
