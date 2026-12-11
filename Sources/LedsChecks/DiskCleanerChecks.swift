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
/// Set them with `withFake`.
func fakeDocker() -> (script: URL, state: URL) {
    let dir = FileManager.default.temporaryDirectory.appending(path: "leds-docker-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = dir.appending(path: "docker")
    let state = dir.appending(path: "pruned")
    let body = """
    #!/bin/sh
    \(fakeEnvLine)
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

/// Fake CLIs run with only HOME and PATH (ToolCLI drops everything else),
/// so they read their knobs from `fake.env` next to the script.
let fakeEnvLine = #"[ -f "$(dirname "$0")/fake.env" ] && . "$(dirname "$0")/fake.env""#

/// Writes `vars` for the fake CLI at `script`, then runs `body` with cleanup
/// not redirected (a redirect hides every CLI).
func withFake<T>(_ script: URL, _ vars: [String: String], _ body: () -> T) -> T {
    let file = script.deletingLastPathComponent().appending(path: "fake.env")
    let lines = vars.map { "\($0.key)='\($0.value)'" }.sorted().joined(separator: "\n")
    FileManager.default.createFile(atPath: file.path, contents: Data(lines.utf8))
    defer { try? FileManager.default.removeItem(at: file) }
    return withEnv(["LEDS_CLEANUP_ROOT": nil], body)
}

/// A shell script standing in for the pnpm CLI, with a store holding:
/// `orphan` (100 KB, nothing uses it), `used` (50 KB, hard-linked into the
/// project), `cloned` (80 KB, cloned into the project as pnpm does on
/// APFS), an index `.json`, and a stray folder and file that prune leaves alone.
/// The fake prune is pnpm 10's rule: unlink each non-`.json` file directly
/// under `files/<xx>/` whose link count is 1.
/// FAKE_PNPM_STORE is what `store path` prints; FAKE_PNPM_EXIT,
/// FAKE_PNPM_PRUNE_EXIT, FAKE_PNPM_SLEEP (store path) and
/// FAKE_PNPM_PRUNE_SLEEP simulate failures and slow runs; FAKE_PNPM_VERSION
/// is what `--version` prints (10.24.0 by default, each call logged to `versions`). Each `store path`
/// call is logged to `asked`; `env` holds the environment it ran with.
func fakePnpm() -> (script: URL, store: URL, project: URL, asked: URL, env: URL) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appending(path: "leds-pnpm-\(UUID().uuidString)")
    let store = dir.appending(path: "store/v10")
    let project = dir.appending(path: "project/node_modules")
    let files = store.appending(path: "files/00")
    for d in [files.appending(path: "stray"), store.appending(path: "index/00"), project] {
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
    }
    fm.createFile(atPath: files.appending(path: "orphan").path, contents: Data(repeating: 1, count: 100_000))
    fm.createFile(atPath: files.appending(path: "used").path, contents: Data(repeating: 2, count: 50_000))
    fm.createFile(atPath: files.appending(path: "cloned").path, contents: Data(repeating: 3, count: 80_000))
    fm.createFile(atPath: files.appending(path: "abc-index.json").path, contents: Data(repeating: 4, count: 10_000))
    fm.createFile(atPath: files.appending(path: "stray/inner").path, contents: Data(repeating: 5, count: 10_000))
    fm.createFile(atPath: store.appending(path: "index/00/meta.json").path, contents: Data(count: 10_000))
    fm.createFile(atPath: store.appending(path: "files/stray").path, contents: Data(count: 10))
    try? fm.linkItem(at: files.appending(path: "used"), to: project.appending(path: "used.js"))
    // copyItem clones on APFS: no extra link, blocks shared with the store.
    try? fm.copyItem(at: files.appending(path: "cloned"), to: project.appending(path: "cloned.js"))
    sync()
    let script = dir.appending(path: "pnpm")
    let asked = dir.appending(path: "asked")
    let env = dir.appending(path: "env")
    let body = """
    #!/bin/sh
    \(fakeEnvLine)
    case "$1 $2" in
      "--version ")
        echo version >> "\(dir.path)/versions"
        printf '%s\\n' "${FAKE_PNPM_VERSION-10.24.0}" ;;
      "store path")
        echo asked >> "\(asked.path)"; env > "\(env.path)"
        [ -n "$FAKE_PNPM_SLEEP" ] && sleep "$FAKE_PNPM_SLEEP"
        printf '%s\\n' "$FAKE_PNPM_STORE" ;;
      "store prune")
        [ -n "$FAKE_PNPM_PRUNE_SLEEP" ] && sleep "$FAKE_PNPM_PRUNE_SLEEP"
        find "$FAKE_PNPM_STORE/files" -mindepth 2 -maxdepth 2 -type f -links 1 ! -name '*.json' -delete
        exit ${FAKE_PNPM_PRUNE_EXIT:-${FAKE_PNPM_EXIT:-0}} ;;
    esac
    exit ${FAKE_PNPM_EXIT:-0}
    """
    fm.createFile(atPath: script.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
    return (script, store, project, asked, env)
}

/// Free space readings handed out in order, then the last one again.
func scriptedVolume(_ readings: [Int64?]) -> @Sendable (URL) -> Int64? {
    let box = LockedCache<Int, Int>()
    return { _ in
        let i = box.value(0) ?? 0
        box.set(0, i + 1)
        return readings.isEmpty ? nil : readings[min(i, readings.count - 1)]
    }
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
        return withFake(docker.script, ["FAKE_DOCKER_STATE": docker.state.path]) {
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
        return withFake(docker.script, ["FAKE_DOCKER_EXIT": "1"]) {
            DockerCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: false, installed: true) && DockerCLI.prune() == (0, 2)
        }
    }
    check("Docker CLI calls time out") {
        SystemHooks.dockerCandidates = [docker.script.path]
        SystemHooks.dockerTimeout = 0.3
        defer { SystemHooks.dockerCandidates = nil; SystemHooks.dockerTimeout = 30 }
        return withFake(docker.script, ["FAKE_DOCKER_SLEEP": "5"]) { !DockerCLI.measure().readable }
    }
    check("Docker CLI that cannot launch counts as failed") {
        let notExecutable = docker.script.deletingLastPathComponent().appending(path: "broken")
        FileManager.default.createFile(atPath: notExecutable.path, contents: Data("#!/nonexistent/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        SystemHooks.dockerCandidates = [notExecutable.path]
        defer { SystemHooks.dockerCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) { !DockerCLI.measure().readable }
    }

    // MARK: pnpm CLI

    let realVolume = SystemHooks.volumeAvailable
    /// Each check gets a fresh fake, an empty store-path cache and the real
    /// volume reading back afterwards.
    func withPnpm<T>(_ body: ((script: URL, store: URL, project: URL, asked: URL, env: URL)) -> T) -> T {
        let pnpm = fakePnpm()
        PnpmCLI.storeCache.removeAll()
        PnpmCLI.versionCache.removeAll()
        SystemHooks.pnpmCandidates = [pnpm.script.path]
        defer {
            SystemHooks.pnpmCandidates = nil
            SystemHooks.pnpmTimeout = 30
            SystemHooks.volumeAvailable = realVolume
            PnpmCLI.storeCache.removeAll()
            PnpmCLI.versionCache.removeAll()
            try? FileManager.default.removeItem(at: pnpm.script.deletingLastPathComponent())
        }
        return body(pnpm)
    }

    check("pnpm is not installed when no CLI is found") {
        SystemHooks.pnpmCandidates = ["/nonexistent/pnpm"]
        defer { SystemHooks.pnpmCandidates = nil }
        return withEnv(["LEDS_CLEANUP_ROOT": nil]) {
            PnpmCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: false, installed: false) && PnpmCLI.prune() == (0, 0)
        }
    }
    check("pnpm is never touched while cleanup is redirected") {
        withPnpm { _ in withEnv(["LEDS_CLEANUP_ROOT": "/tmp/leds-root"]) { PnpmCLI.executable == nil } }
    }
    check("pnpm looks in standalone, Volta, Homebrew and nvm installs, newest Node first") {
        let home = FileManager.default.temporaryDirectory.appending(path: "leds-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let node = home.appending(path: ".nvm/versions/node")
        for name in ["v9.11.0", "v20.19.0", "v18.20.8", "system"] {
            try? FileManager.default.createDirectory(at: node.appending(path: name), withIntermediateDirectories: true)
        }
        let h = home.path
        let expected = [
            "\(h)/Library/pnpm/pnpm", "\(h)/.local/share/pnpm/pnpm", "\(h)/.volta/bin/pnpm",
            "/opt/homebrew/bin/pnpm", "/usr/local/bin/pnpm",
            "\(h)/.nvm/versions/node/v20.19.0/bin/pnpm", "\(h)/.nvm/versions/node/v18.20.8/bin/pnpm",
            "\(h)/.nvm/versions/node/v9.11.0/bin/pnpm",
        ]
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        let found = withEnv(["LEDS_CLEANUP_ROOT": nil]) { PnpmCLI.executable }
        return PnpmCLI.defaultCandidates(home: h) == expected && PnpmCLI.nvmCandidates(home: "/nonexistent").isEmpty
            && (found.map { PnpmCLI.defaultCandidates(home: realHome).contains($0.path) } ?? true)
    }
    check("pnpm counts what prune removes at the size it frees, cloned files at their unshared size") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                let fm = FileManager.default
                let files = pnpm.store.appending(path: "files/00")
                let orphan = FileCleanup.allocatedSize(of: files.appending(path: "orphan"))
                // The clone shares every block with the store file.
                let shared = FileCleanup.privateSize(of: files.appending(path: "cloned"))
                let scan = PnpmCLI.measure()
                SystemHooks.volumeAvailable = scriptedVolume([1_000_000, 1_000_000 + orphan])
                let pruned = PnpmCLI.prune()
                let after = PnpmCLI.measure()
                let kept = ["used", "abc-index.json", "stray/inner", "../stray"].allSatisfy { fm.fileExists(atPath: files.appending(path: $0).path) }
                let projectIntact = fm.contents(atPath: pnpm.project.appending(path: "cloned.js").path) == Data(repeating: 3, count: 80_000)
                    && fm.fileExists(atPath: pnpm.project.appending(path: "used.js").path)
                return orphan >= 100_000 && shared == 0
                    && scan == CategoryScan(bytes: orphan, items: 2, readable: true, installed: true)
                    && pruned == (orphan, 0) && after == CategoryScan(bytes: 0, items: 0, readable: true, installed: true)
                    && !fm.fileExists(atPath: files.appending(path: "orphan").path)
                    && !fm.fileExists(atPath: files.appending(path: "cloned").path)
                    && kept && projectIntact
            }
        }
    }
    check("pnpm reports freed space only when the volume can be read, never below zero") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                SystemHooks.volumeAvailable = scriptedVolume([])
                let unknown = PnpmCLI.prune()
                SystemHooks.volumeAvailable = scriptedVolume([500, 200])
                let shrank = PnpmCLI.prune()
                let real = realVolume(pnpm.store) ?? 0
                return unknown == (0, 0) && shrank == (0, 0) && real > 0 && realVolume(URL(fileURLWithPath: "/nonexistent/x")) == nil
            }
        }
    }
    check("pnpm asks for its store once and again after the store is gone") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                SystemHooks.volumeAvailable = scriptedVolume([0])
                _ = PnpmCLI.measure()
                _ = PnpmCLI.prune()
                _ = PnpmCLI.measure()
                let once = (try? String(contentsOf: pnpm.asked, encoding: .utf8))?.split(separator: "\n").count
                try? FileManager.default.removeItem(at: pnpm.store)
                _ = PnpmCLI.measure()
                let twice = (try? String(contentsOf: pnpm.asked, encoding: .utf8))?.split(separator: "\n").count
                return once == 1 && twice == 2
            }
        }
    }
    check("pnpm runs with only HOME and PATH, Apple Silicon Homebrew first") {
        withPnpm { pnpm in
            withEnv(["npm_config_store_dir": "/elsewhere"]) {
                withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                    _ = PnpmCLI.measure()
                    let env = (try? String(contentsOf: pnpm.env, encoding: .utf8)) ?? ""
                    let dir = pnpm.script.deletingLastPathComponent().path
                    return !env.contains("npm_config_store_dir") && !env.contains("LEDS_")
                        && env.contains("HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)\n")
                        && env.contains("PATH=\(dir):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin\n")
                        && ToolCLI.environment(for: pnpm.script).keys.sorted() == ["HOME", "PATH"]
                }
            }
        }
    }
    check("pnpm counts a store without files as empty") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.appending(path: "index").path]) {
                PnpmCLI.measure() == CategoryScan(bytes: 0, items: 0, readable: true, installed: true)
            }
        }
    }
    check("pnpm reports a CLI that cannot name its store") {
        withPnpm { pnpm in
            let unreadable = CategoryScan(bytes: 0, items: 0, readable: false, installed: true)
            let failing = withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_EXIT": "1"]) {
                PnpmCLI.measure() == unreadable && PnpmCLI.prune() == (0, 1)
            }
            // An empty or relative answer is not a store either, and nothing is pruned.
            let empty = withFake(pnpm.script, [:]) { PnpmCLI.measure() == unreadable }
            let relative = withFake(pnpm.script, ["FAKE_PNPM_STORE": "store/v10"]) { PnpmCLI.measure() == unreadable && PnpmCLI.prune() == (0, 1) }
            let orphan = pnpm.store.appending(path: "files/00/orphan")
            return failing && empty && relative && FileManager.default.fileExists(atPath: orphan.path)
        }
    }
    check("pnpm counts a failed prune") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.appending(path: "index").path, "FAKE_PNPM_PRUNE_EXIT": "1"]) {
                SystemHooks.volumeAvailable = scriptedVolume([100])
                return PnpmCLI.prune() == (0, 1)
            }
        }
    }
    check("pnpm store path times out, prune runs to the end") {
        withPnpm { pnpm in
            SystemHooks.pnpmTimeout = 0.3
            let slowPath = withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_SLEEP": "5"]) { !PnpmCLI.measure().readable }
            let slowPrune = withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_PRUNE_SLEEP": "1"]) {
                SystemHooks.volumeAvailable = scriptedVolume([0])
                return PnpmCLI.prune() == (0, 0)
                    && !FileManager.default.fileExists(atPath: pnpm.store.appending(path: "files/00/orphan").path)
            }
            return slowPath && slowPrune
        }
    }
    check("pnpm reads versions as three numbers") {
        PnpmCLI.parseVersion("10.24.0\n") == [10, 24, 0] && PnpmCLI.parseVersion("12.0.0-rc.1") == [12, 0, 0]
            && PnpmCLI.parseVersion("") == nil && PnpmCLI.parseVersion("11.28") == nil
            && PnpmCLI.parseVersion("11..9") == nil && PnpmCLI.parseVersion("v11.2.3") == nil
            && PnpmCLI.parseVersion("1.2.-3") == nil
    }
    check("pnpm is sized only before 11.28.9, when prune went by link count alone") {
        withPnpm { pnpm in
            let unsized = CategoryScan(bytes: 0, items: 0, readable: true, installed: true, sized: false)
            func scan(_ version: String) -> CategoryScan {
                PnpmCLI.versionCache.removeAll()
                return withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_VERSION": version]) { PnpmCLI.measure() }
            }
            let old = scan("11.28.8"), first = scan("11.28.9"), newer = scan("12.29.0"), odd = scan("next")
            // An unreadable --version counts as newer too.
            PnpmCLI.versionCache.removeAll()
            let failing = withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_VERSION": "9.0.0"]) {
                PnpmCLI.prunesByLinkCount(URL(fileURLWithPath: "/nonexistent/pnpm"))
            }
            return old.sized && old.items == 2 && first == unsized && newer == unsized && odd == unsized && !failing
        }
    }
    check("pnpm from 11.28.9 still prunes and reports the freed space") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_VERSION": "12.29.0"]) {
                SystemHooks.volumeAvailable = scriptedVolume([1_000, 9_000])
                return PnpmCLI.prune() == (8_000, 0)
            }
        }
    }
    check("pnpm asks for its version once until the CLI changes") {
        withPnpm { pnpm in
            withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                let log = pnpm.script.deletingLastPathComponent().appending(path: "versions")
                func asked() -> Int { (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").count ?? 0 }
                _ = PnpmCLI.measure()
                _ = PnpmCLI.measure()
                let once = asked()
                // An upgrade replaces the CLI file.
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: pnpm.script.path)
                _ = PnpmCLI.measure()
                return once == 1 && asked() == 2
            }
        }
    }
    check("pnpm counts the allocated size where the volume reports no unshared size") {
        withPnpm { pnpm in
            let files = pnpm.store.appending(path: "files")
            let allocated = ["orphan", "cloned"].map { FileCleanup.allocatedSize(of: files.appending(path: "00/\($0)")) }.reduce(0, +)
            let u = PnpmCLI.unreferenced(in: files, unshared: { _ in nil })
            return u.items == 2 && u.bytes == allocated
        }
    }
    check("FileCleanup has no unshared size for a missing file or a volume without clones") {
        FileCleanup.privateSize(of: URL(fileURLWithPath: "/nonexistent/file")) == nil
            && FileCleanup.privateSize(of: URL(fileURLWithPath: "/dev/null")) == nil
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
        check("DiskCleaner says when Finder emptied a Trash it could not measure") {
            let root = seededCleanupRoot()
            let trash = root.appending(path: ".Trash")
            try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            chmod(trash.path, 0o000)
            defer {
                chmod(trash.path, 0o755)
                try? FileManager.default.removeItem(at: root)
            }
            ScriptRecorder(ScriptResult(status: 0, stderr: "")).install()
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.clean([.trash]) }
                return c.lastResult == "Freed \(Format.file(0)) plus the Trash (size unknown without Full Disk Access)"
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
                let removed = runAsync { await DiskCleaner.delete(.logs, minimumAge: .month) } ?? CleanupResult(bytes: 0, failed: 1)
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
        check("DiskCleaner measures a category again when its age changes while measuring") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            seedAgedItem(in: root.appending(path: "Library/Caches"), name: "stale", days: 20)
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                var asked = 0
                // The first read (before measuring) sees no age; the pick
                // lands while the files are measured.
                c.minimumAge = { category in
                    guard category == .userCaches else { return category.defaultAge }
                    asked += 1
                    return asked == 1 ? .none : .weeks2
                }
                _ = runAsync { await c.scan([.userCaches, .logs]) }
                return c.scans[.userCaches]?.items == 1 && c.scans[.logs]?.items == 1 && asked == 4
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
                DiskCleaner.measure(.docker).installed == false && runAsync { await DiskCleaner.delete(.docker) } == CleanupResult(bytes: 0, failed: 0)
            }
        }
        check("DiskCleaner delegates pnpm to its CLI") {
            withPnpm { pnpm in
                withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path]) {
                    SystemHooks.volumeAvailable = scriptedVolume([0, 4_096])
                    // An age is ignored: pnpm decides what is unreferenced.
                    let scan = DiskCleaner.measure(.pnpm, minimumAge: .month)
                    let removed = runAsync { await DiskCleaner.delete(.pnpm, minimumAge: .month) }
                    return scan.installed && scan.items == 2 && removed == CleanupResult(bytes: 4_096, failed: 0)
                        && FileManager.default.fileExists(atPath: pnpm.project.appending(path: "used.js").path)
                }
            }
        }
        check("DiskCleaner passes an unsized pnpm scan through its backend") {
            withPnpm { pnpm in
                withFake(pnpm.script, ["FAKE_PNPM_STORE": pnpm.store.path, "FAKE_PNPM_VERSION": "11.28.9"]) {
                    DiskCleaner.measure(.pnpm) == CategoryScan(bytes: 0, items: 0, readable: true, installed: true, sized: false)
                }
            }
        }
        check("DiskCleaner measures only the categories asked for and keeps the rest") {
            let root = seededCleanupRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            return withEnv(["LEDS_CLEANUP_ROOT": root.path]) {
                let c = DiskCleaner()
                _ = runAsync { await c.scan() }
                let logs = c.scans[.logs]
                seedAgedItem(in: root.appending(path: "Library/Logs"), name: "new", days: 0)
                seedAgedItem(in: root.appending(path: "Library/Caches"), name: "new", days: 0)
                _ = runAsync { await c.scan([.userCaches]) }
                let partial = c.scans[.logs] == logs && c.scans[.userCaches]?.items == 2
                // A clean measures what it cleaned, not every tool.
                _ = runAsync { await c.clean([.logs]) }
                return partial && c.scans[.logs]?.items == 0 && c.scans[.userCaches]?.items == 2 && c.scans.count == CleanupCategory.allCases.count
            }
        }
    }
}
