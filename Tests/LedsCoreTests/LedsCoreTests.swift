import Foundation
import Testing

/// Hands a continuation's result over once: from the run-loop block or the
/// timeout, whichever comes first.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    func resume(_ value: T) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

private enum MainRunLoopOutcome: Sendable {
    case finished([FailedCheck])
    case timedOut
}

/// Runs `body` on the main thread from a main run-loop block rather than a
/// main-queue job. Checks pump RunLoop.main to let main-actor tasks finish;
/// inside a main-queue job the serial main queue could not drain and they
/// would hang. Each failed check becomes an issue at its own line.
///
/// If the block has not finished within `timeout` (the main thread is not
/// running its run loop, or a check is stuck), the test fails instead of
/// hanging the run. A stuck block keeps the main thread, so later tests
/// time out too; the first timeout is the one to look at.
func onMainRunLoop(timeout: Duration = .seconds(120), _ body: @escaping @Sendable () -> Void) async {
    let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<MainRunLoopOutcome, Never>) in
        let once = Once(continuation)
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            body()
            once.resume(.finished(takeFailedChecks()))
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        Task.detached {
            try? await Task.sleep(for: timeout)
            once.resume(.timedOut)
        }
    }
    switch outcome {
    case .timedOut:
        Issue.record("checks did not finish within \(timeout) on the main run loop")
    case .finished(let failed):
        for f in failed {
            Issue.record(Comment(rawValue: f.name), sourceLocation: SourceLocation(
                fileID: f.fileID, filePath: f.filePath, line: f.line, column: f.column))
        }
    }
}

// Serialized: checks swap process-wide seams (SystemHooks, environment
// variables, the helper socket path), so they must not overlap.
@Suite(.serialized)
struct LedsCoreTests {
    init() {
        // Fake helper sockets may write to peers that already closed; report
        // EPIPE instead of letting SIGPIPE kill the run.
        signal(SIGPIPE, SIG_IGN)
    }

    @Test func helperCommand() async { await onMainRunLoop { runHelperCommandChecks() } }
    @Test func smcValueDecoding() async { await onMainRunLoop { runSMCValueDecodingChecks() } }
    @Test func layoutAndHelpers() async { await onMainRunLoop { runLayoutAndHelpersChecks() } }
    @Test func fileCleanup() async { await onMainRunLoop { runFileCleanupChecks() } }
    @Test func helperEngine() async { await onMainRunLoop { runHelperEngineChecks() } }
    @Test func automationRules() async { await onMainRunLoop { runAutomationRulesChecks() } }
    @Test func liveHardware() async { await onMainRunLoop { runLiveHardwareChecks() } }
    @Test func coreCoverage() async { await onMainRunLoop { runCoreCoverageChecks() } }
    @Test func format() async { await onMainRunLoop { runFormatChecks() } }
    @Test func appValues() async { await onMainRunLoop { runAppValueChecks() } }
    @Test func preferences() async { await onMainRunLoop { runPreferencesChecks() } }
    @Test func samplers() async { await onMainRunLoop { runSamplerChecks() } }
    @Test func helperClient() async { await onMainRunLoop { runHelperClientChecks() } }
    @Test func diskCleaner() async { await onMainRunLoop { runDiskCleanerChecks() } }
    @Test func appModel() async { await onMainRunLoop { runAppModelChecks() } }
    @Test func simulatedFans() async { await onMainRunLoop { runSimulatedFanChecks() } }
    @Test func helperDaemon() async { await onMainRunLoop { runHelperDaemonChecks() } }
    @Test func processes() async { await onMainRunLoop { runProcessChecks() } }
    @Test func helperProcesses() async { await onMainRunLoop { runHelperProcessChecks() } }
}
