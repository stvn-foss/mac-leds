import Foundation
@testable import LedsCore

/// Scratch cleanup root with caches, logs and Xcode DerivedData.
func seededCleanupRoot() -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "leds-clean-\(UUID().uuidString)")
    for dir in ["Library/Caches/demo", "Library/Logs/demo", "Library/Developer/Xcode/DerivedData/demo", "tmp"] {
        try? FileManager.default.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
    }
    for dir in ["Library/Caches/demo", "Library/Logs/demo", "Library/Developer/Xcode/DerivedData/demo"] {
        FileManager.default.createFile(atPath: root.appending(path: "\(dir)/blob").path, contents: Data(count: 100_000))
    }
    return root
}

/// Adds `name` with a file inside to `dir`, last modified `days` ago.
func seedAgedItem(in dir: URL, name: String, days: Double) {
    let fm = FileManager.default
    let item = dir.appending(path: name)
    try? fm.createDirectory(at: item, withIntermediateDirectories: true)
    fm.createFile(atPath: item.appending(path: "blob").path, contents: Data(count: 100_000))
    let date = Date().addingTimeInterval(-days * 86_400)
    // Children before parents: writing the file touched the folder.
    for path in [item.appending(path: "blob").path, item.path] {
        try? fm.setAttributes([.modificationDate: date], ofItemAtPath: path)
    }
}

/// A shell script standing in for the Docker CLI. FAKE_DOCKER_STATE marks a
/// completed prune; FAKE_DOCKER_EXIT and FAKE_DOCKER_SLEEP simulate failures.
func fakeDocker() -> (script: URL, state: URL) {
    let dir = FileManager.default.temporaryDirectory.appending(path: "leds-docker-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = dir.appending(path: "docker")
    let state = dir.appending(path: "pruned")
    let body = """
    #!/bin/sh
    [ -n "$FAKE_DOCKER_SLEEP" ] && sleep "$FAKE_DOCKER_SLEEP"
    case "$1 $2" in
      "system df") printf 'Images\\t1GB\\n'; if [ -f "$FAKE_DOCKER_STATE" ]; then printf 'Build Cache\\t0B\\n'; else printf 'Build Cache\\t2GB (40%%)\\n'; fi ;;
      "images --filter") [ -f "$FAKE_DOCKER_STATE" ] || printf '100MB\\n' ;;
      "builder prune") touch "$FAKE_DOCKER_STATE" ;;
    esac
    exit ${FAKE_DOCKER_EXIT:-0}
    """
    FileManager.default.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
    return (script, state)
}

/// A shell script standing in for the pnpm CLI, and a store holding one
/// file nothing links to (100 KB) and one a project hard-links (50 KB).
/// FAKE_PNPM_STORE is what `store path` prints; FAKE_PNPM_EXIT,
/// FAKE_PNPM_PRUNE_EXIT and FAKE_PNPM_SLEEP simulate failures.
func fakePnpm() -> (script: URL, store: URL, project: URL) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appending(path: "leds-pnpm-\(UUID().uuidString)")
    let store = dir.appending(path: "store/v10")
    let project = dir.appending(path: "project/node_modules/used.js")
    try? fm.createDirectory(at: store.appending(path: "files/00"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: store.appending(path: "index/00"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: project.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: store.appending(path: "files/00/orphan").path, contents: Data(count: 100_000))
    fm.createFile(atPath: store.appending(path: "files/00/used").path, contents: Data(count: 50_000))
    fm.createFile(atPath: store.appending(path: "index/00/meta.json").path, contents: Data(count: 10_000))
    try? fm.linkItem(at: store.appending(path: "files/00/used"), to: project)
    let script = dir.appending(path: "pnpm")
    let body = """
    #!/bin/sh
    [ -n "$FAKE_PNPM_SLEEP" ] && sleep "$FAKE_PNPM_SLEEP"
    case "$1 $2" in
      "store path") printf '%s\\n' "$FAKE_PNPM_STORE" ;;
      "store prune") find "$FAKE_PNPM_STORE/files" -type f -links 1 -delete; exit ${FAKE_PNPM_PRUNE_EXIT:-${FAKE_PNPM_EXIT:-0}} ;;
    esac
    exit ${FAKE_PNPM_EXIT:-0}
    """
    fm.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
    return (script, store, project)
}

func withEnv<T>(_ vars: [String: String?], _ body: () -> T) -> T {
    let saved = vars.keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
    for (k, v) in vars { if let v { setenv(k, v, 1) } else { unsetenv(k) } }
    defer { for (k, v) in saved { if let v { setenv(k, v, 1) } else { unsetenv(k) } } }
    return body()
}

func runDiskCleanerChecks() {
    // MARK: Docker CLI

    let docker = fakeDocker()
    defer { try? FileManager.default.removeItem(at: docker.script.deletingLastPathComponent()) }
    check("Docker is not installed when no CLI is found") {
        SystemHooks.dockerCandidates = ["/nonexistent/docker"]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            DockerCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: false, installed: false) && DockerCLI.prune() == (0, 0)
        }
    }
    check("Docker is never touched while cleanup is redirected") {
        SystemHooks.dockerCandidates = [docker.script.path]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": "/tmp/leds-root"]) { DockerCLI.executable == nil }
    }
    check("Docker default candidates are standard install paths") {
        withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            DockerCLI.executable.map { $0.lastPathComponent == "docker" } ?? true
        }
    }
    check("Docker measures build cache and dangling images, then prunes them") {
        SystemHooks.dockerCandidates = [docker.script.path]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_DOCKER_STATE": docker.state.path]) {
            let before = DockerCLI.measure()
            let pruned = DockerCLI.prune()
            let after = DockerCLI.measure()
            return before == CategoryScan(bytes: 2_100_000_000, items: 1, readable: true, installed: true)
                && pruned == (2_100_000_000, 0) && after.bytes == 0
        }
    }
    check("Docker reports an engine that is not running") {
        SystemHooks.dockerCandidates = [docker.script.path]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_DOCKER_EXIT": "1"]) {
            DockerCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: false, installed: true) && DockerCLI.prune() == (0, 2)
        }
    }
    check("Docker CLI calls time out") {
        SystemHooks.dockerCandidates = [docker.script.path]
        SystemHooks.dockerTimeout = 0.3
        defer { SystemHooks.dockerCandidates = nil; SystemHooks.dockerTimeout = 30 }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_DOCKER_SLEEP": "5"]) { !DockerCLI.measure().readable }
    }
    check("Docker CLI that cannot launch counts as failed") {
        let notExecutable = docker.script.deletingLastPathComponent().appending(path: "broken")
        FileManager.default.createFile(atPath: notExecutable.path, contents: Data("#!/nonexistent/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        SystemHooks.dockerCandidates = [notExecutable.path]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) { !DockerCLI.measure().readable }
    }

    // MARK: pnpm CLI

    check("pnpm is not installed when no CLI is found") {
        SystemHooks.pnpmCandidates = ["/nonexistent/pnpm"]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            PnpmCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: false, installed: false) && PnpmCLI.prune() == (0, 0)
        }
    }
    check("pnpm is never touched while cleanup is redirected") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": "/tmp/leds-root"]) { PnpmCLI.executable == nil }
    }
    check("pnpm default candidates are standard install paths") {
        withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            PnpmCLI.executable.map { $0.lastPathComponent == "pnpm" } ?? true
        }
    }
    check("pnpm measures store files nothing links to, then prunes them") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.path]) {
            let fm = FileManager.default
            let orphan = FileCleanup.allocatedSize(of: pnpm.store.appending(path: "files/00/orphan"))
            let before = PnpmCLI.measure()
            let pruned = PnpmCLI.prune()
            let after = PnpmCLI.measure()
            return before == CategoryScan(bytes: orphan, items: 1, readable: true, installed: true)
                && orphan >= 100_000 && pruned == (orphan, 0) && after.bytes == 0 && after.readable
                && !fm.fileExists(atPath: pnpm.store.appending(path: "files/00/orphan").path)
                && fm.fileExists(atPath: pnpm.store.appending(path: "files/00/used").path)
                && fm.fileExists(atPath: pnpm.project.path)
        }
    }
    check("pnpm counts a store without files as empty") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.appending(path: "index").path]) {
            PnpmCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: true, installed: true)
        }
    }
    check("pnpm reports a CLI that cannot name its store") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer { SystemHooks.pnpmCandidates = nil }
        let unreadable = CategoryScan(bytes: 0, items: 0, readable: false, installed: true)
        let failing = withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_EXIT": "1"]) {
            PnpmCLI.measure() == unreadable && PnpmCLI.prune() == (0, 1)
        }
        // An empty or relative answer is not a store either.
        let empty = withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": nil]) { PnpmCLI.measure() == unreadable }
        let relative = withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": "store/v10"]) { PnpmCLI.measure() == unreadable }
        return failing && empty && relative
    }
    check("pnpm counts a failed prune") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.appending(path: "index").path, "FAKE_PNPM_PRUNE_EXIT": "1"]) {
            PnpmCLI.prune() == (0, 1)
        }
    }
    check("pnpm CLI calls time out") {
        let pnpm = fakePnpm()
        defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        SystemHooks.pnpmTimeout = 0.3
        defer { SystemHooks.pnpmCandidates = nil; SystemHooks.pnpmTimeout = 120 }
        return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_SLEEP": "5"]) { !PnpmCLI.measure().readable }
    }

    // MARK: DiskCleaner

    MainActor.assumeIsolated {
        check("DiskCleaner scans categories under the cleanup root") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.scan() }
                return c.scans[.userCaches]?.bytes ?? 0 > 0 && c.scans[.docker]?.installed == false
                    && c.scans[.pnpm]?.installed == false
                    && c.installedDeveloperTools == [.xcode] && c.scans[.npm]?.installed == false
                    && c.selectedBytes == (c.scans[.userCaches]!.bytes + c.scans[.logs]!.bytes + c.scans[.temporary]!.bytes)
            }
        }
        check("DiskCleaner cleans selected categories and empties Trash through Finder") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let rec = ScriptRecorder(ScriptResult(status: 0, stderr: ""))
            rec.install()
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.scan() }
                let freed = runAsync { await c.clean([.userCaches, .trash, .npm]) } ?? 0
                let cachesLeft = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Library/Caches").path))?.count
                return freed > 0 && cachesLeft == 0 && c.lastRun != nil && c.lastResult?.hasPrefix("Freed") == true
                    && !(c.lastResult?.contains("skipped") ?? true) && rec.sources == ["tell application \"Finder\" to empty trash"]
            }
        }
        check("DiskCleaner counts a failed Trash and unscanned categories") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            ScriptRecorder(ScriptResult(status: 1, stderr: "")).install()
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.clean([.trash, .logs]) }
                return c.lastResult?.contains("1 item(s) in use or protected were skipped") == true
            }
        }
        check("DiskCleaner ignores empty or overlapping requests") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                let none = runAsync { await c.clean([]) }
                let first = AsyncBox<Int64>()
                Task { @MainActor in first.value = await c.clean([.logs]) }
                pump { c.cleaning }
                let overlap = runAsync { await c.clean([.logs]) }
                pump { first.value != nil }
                let scanning = AsyncBox<Bool>()
                Task { @MainActor in await c.scan(); scanning.value = true }
                pump { c.scanning }
                _ = runAsync { await c.scan() }  // returns at once while a scan is running
                pump { scanning.value != nil }
                return none == 0 && overlap == 0 && first.value != nil
            }
        }
        check("DiskCleaner reports nothing before its first scan") {
            let c = DiskCleaner()
            return c.selectedBytes == 0 && c.installedDeveloperTools.isEmpty
        }
        check("DiskCleaner leaves out uninstalled tools from the selected size") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.scan() }
                c.selection = [.npm, .xcode]
                return c.selectedBytes == c.scans[.xcode]?.bytes
            }
        }
        check("DiskCleaner counts and cleans only items past the category's age") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let caches = root.appending(path: "Library/Caches")
            seedAgedItem(in: caches, name: "stale", days: 20)
            seedAgedItem(in: caches, name: "recent", days: 10)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                c.minimumAge = { $0 == .userCaches ? .weeks2 : $0.defaultAge }
                _ = runAsync { await c.scan() }
                let counted = c.scans[.userCaches]?.items
                let freed = runAsync { await c.clean([.userCaches, .logs]) } ?? 0
                let cachesLeft = (try? FileManager.default.contentsOfDirectory(atPath: caches.path))?.sorted()
                let logsLeft = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Library/Logs").path))?.count
                // Logs keep their own age (none), so the fresh log folder goes.
                return counted == 1 && freed > 0 && cachesLeft == ["demo", "recent"] && logsLeft == 0
                    && c.scans[.userCaches]?.items == 0
            }
        }
        check("DiskCleaner uses each category's default age on its own") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            seedAgedItem(in: root.appending(path: "tmp"), name: "old", days: 4)
            seedAgedItem(in: root.appending(path: "tmp"), name: "new", days: 2)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.clean([.temporary]) }
                return (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "tmp").path)) == ["new"]
            }
        }
        check("DiskCleaner measure and delete take an explicit age") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let logs = root.appending(path: "Library/Logs")
            seedAgedItem(in: logs, name: "stale", days: 40)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let all = DiskCleaner.measure(.logs).items
                let old = DiskCleaner.measure(.logs, minimumAge: .month).items
                let removed = DiskCleaner.delete(.logs, minimumAge: .month)
                let left = try? FileManager.default.contentsOfDirectory(atPath: logs.path)
                return all == 2 && old == 1 && removed.bytes > 0 && removed.failed == 0 && left == ["demo"]
            }
        }
        check("DiskCleaner never applies an age to Trash or Docker") {
            DiskCleaner.effectiveAge(.trash, .month) == 0 && DiskCleaner.effectiveAge(.docker, .week) == 0
                && DiskCleaner.effectiveAge(.logs, nil) == 0 && DiskCleaner.effectiveAge(.temporary, nil) == 3 * 86_400
                && DiskCleaner.effectiveAge(.simulator, .weeks2) == 14 * 86_400
        }
        check("DiskCleaner measures again when an age changes during a scan") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            seedAgedItem(in: root.appending(path: "Library/Caches"), name: "stale", days: 20)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                let age = AsyncBox<CleanupAge>()
                var asked = 0
                c.minimumAge = { category in
                    if category == .userCaches { asked += 1 }
                    return category == .userCaches ? age.value ?? .none : category.defaultAge
                }
                let done = AsyncBox<Bool>()
                Task { @MainActor in await c.scan(); done.value = true }
                pump { c.scanning }
                // The running scan counts both cache items; the pick's own
                // request returns at once, as a second scan would.
                age.value = .weeks2
                _ = runAsync { await c.scan() }
                pump { done.value != nil }
                return c.scans[.userCaches]?.items == 1 && asked >= 3 && !c.scanning
            }
        }
        check("DiskCleaner runs one scan at a time") {
            let c = DiskCleaner()
            let done = AsyncBox<Int>()
            Task { @MainActor in await c.scan() }
            Task { @MainActor in
                let wasScanning = c.scanning
                await c.scan()  // returns at once: the first scan holds the flag
                done.value = wasScanning ? 1 : 0
            }
            pump(20) { done.value != nil && !c.scanning }
            return done.value == 1
        }
        check("DiskCleaner delegates Docker to its CLI") {
            SystemHooks.dockerCandidates = ["/nonexistent/docker"]
            defer { SystemHooks.dockerCandidates = nil }
            return withEnv(["LEDS_CLEANUP_ROOT": nil]) {
                DiskCleaner.measure(.docker).installed == false && DiskCleaner.delete(.docker) == (0, 0)
            }
        }
        check("DiskCleaner delegates pnpm to its CLI") {
            let pnpm = fakePnpm()
            defer { try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent()) }
            SystemHooks.pnpmCandidates = [pnpm.script.path]
            defer { SystemHooks.pnpmCandidates = nil }
            return withEnv(["LEDS_CLEANUP_ROOT": nil, "FAKE_PNPM_STORE": pnpm.store.path]) {
                // An age is ignored: pnpm decides what is unreferenced.
                let scan = DiskCleaner.measure(.pnpm, minimumAge: 30 * 86_400)
                let removed = DiskCleaner.delete(.pnpm, minimumAge: 30 * 86_400)
                return scan.installed && scan.items == 1 && removed.bytes == scan.bytes && removed.failed == 0
                    && FileManager.default.fileExists(atPath: pnpm.project.path)
            }
        }
    }
}
