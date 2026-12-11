import Foundation
import Testing

/// Runs `body` on the main thread from a main run-loop block rather than a
/// main-queue job. Checks pump RunLoop.main to let main-actor tasks finish;
/// inside a main-queue job the serial main queue could not drain and they
/// would hang. Each failed check becomes an issue on the calling test.
func onMainRunLoop(_ body: @escaping @Sendable () -> Void) async {
    let failed = await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            body()
            done.resume(returning: takeFailedChecks())
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    for name in failed { Issue.record(Comment(rawValue: name)) }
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
