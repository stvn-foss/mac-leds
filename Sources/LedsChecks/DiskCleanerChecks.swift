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

    // MARK: DiskCleaner

    MainActor.assumeIsolated {
        check("DiskCleaner scans categories under the cleanup root") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.scan() }
                return c.scans[.userCaches]?.bytes ?? 0 > 0 && c.scans[.docker]?.installed == false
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
    }
}
