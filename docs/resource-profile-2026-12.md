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
| Idle wakeups (`top`, per 10 s) | **~1,500 (~150/s)** | ~65 | ~75 |

Over 15 min, nothing grows: memory, fds and threads stay flat. There is no leak or unbounded growth (the four `History` buffers are capped at 60 samples).

The `com.leds.helper` column is a pre-rename development build that exists only on the profiling machine; it is not a product issue and the app does not need to handle it. Remove it by hand on that machine.

Issues worth acting on:

1. **The app wakes up far more often than the 5 s timer needs.** About 150 idle wakeups per second suggests something besides the monitor `Timer` is waking the app, possibly menu bar label redraws or observation churn. The cause is not yet confirmed and needs Instruments.
2. **Peak footprint is 129 MB, against a 35 MB steady state.** Memory is released afterwards, but the spike, likely from a disk-cleanup scan or a Settings/popover render (unverified), is 3.7× the baseline.

## Improvement plan

| # | Change | Expected gain | Effort | Door |
|---|---|---|---|---|
| 2 | Profile wakeups with Instruments (Time Profiler + "Energy Log"): run `xctrace record --template 'Activity Monitor' --attach <pid> --time-limit 5m`. Then make the menu bar label diff its text and re-render only on change; check that no `TimelineView` or animation runs while idle | Target < 5 wakeups/s idle | M | Two-way |
| 3 | Raise `Timer.tolerance` from 10 % to 50 % of the interval (≥ 1 s), so the OS can coalesce timers | Fewer CPU wakeups, better energy impact | S | Two-way |
| 4 | Pause the process sampler (and helper `PROCS` calls) on `NSWorkspace.screensDidSleep` and lid closed; resume on wake | Saves 0 CPU while the screen is off | S | Two-way |
| 5 | Make the background process read adaptive: 10 s → 30 s while the popover is closed (the 1 s rate stays when detailed) | About 3× fewer proc_pidinfo sweeps of all PIDs | S | Two-way |
| 6 | Find the source of the 129 MB peak: run `MallocStackLogging=1` plus `memgraph` during a disk scan or Settings open, then stream `DiskCleaner` sizes instead of collecting them | Peak ≤ 60 MB | M | Two-way |
| 7 | Soak test in CI or locally: run the self-test (`scripts/uitest.sh`) for 1 h on a fake system at a 1 s interval, and assert that footprint and fd deltas stay under thresholds (e.g. +5 MB, +0 fds) | Catches regressions before release | M | Two-way |
| 8 | `HelperSocket` client: reuse one persistent connection instead of connect-per-call for `FANS`/`PROCS` at 1 s refresh | Fewer syscalls and helper dispatches | M | Two-way (protocol change; version gate) |

Order: 3 → 2 → 4/5 → 6 → 7 → 8. Item 3 is a one-line change with a measurable win. Item 2 has the biggest potential gain but needs a diagnosis first.

## When to change the plan

- If Instruments shows the wakeups come from AppKit's status item itself (unavoidable), drop item 2's target to the system baseline (~20–40/s for comparable menu bar apps) and lower its priority.
- If users mostly run a 1 s refresh, items 5 and 8 move ahead of 6.
