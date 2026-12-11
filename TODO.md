# TODO

App-wide issues found while reviewing stvn-foss/mac-leds#1. Not caused by that PR; fix in a separate PR.

## Disk cleanup

- [ ] **Recheck the age before deleting.** `FileCleanup` decides an item is old enough, then deletes it later. If something writes to it in between (an npm or Gradle build that is running), it is deleted anyway. Fix: read the modification date again just before removing each item.
- [ ] **Confirm the age walk skips symbolic links.** Finding the newest change inside a folder walks the whole tree. If that walk follows symlinks, a link to `/` or `~` makes it very slow and can keep an old folder alive. Check that it uses `.skipsSymbolicLinks` or `lstat`.
- [ ] **Stop the age walk early.** Once a file newer than the cutoff is found, the folder is known to be recent, so the walk can stop there. Large DerivedData and CoreSimulator folders currently take seconds per scan.

## Checks

- [ ] **Start automatic cleanup directly in tests.** `AppModelChecks` sets `autoDiskThresholdGB = 1_000_000` and waits with `pump(20)`, which depends on timing. Add a way for tests to start automatic cleanup directly.
- [ ] **`HelperDaemonChecks` `FAN_AUTO_ALL`.** The expected answer now depends on the Mac's actual SMC and fan state. Decide whether to keep it that way or mock the SMC, and keep it out of feature PRs.
