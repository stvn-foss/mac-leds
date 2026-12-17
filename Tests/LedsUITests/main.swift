import AppKit
import LedsCore
import LedsTestSupport
import LedsUI
import SwiftUI

/// Command-line options of the UI-test runner.
enum RunnerOptions {
    /// `--fake-system`: run against FakeSystem (simulated helper and fans,
    /// recorded AppleScript, in-memory login items, scratch settings) instead
    /// of this Mac. scripts/uitest.sh passes it unless given `--real`.
    static let fakeSystem = CommandLine.arguments.contains("--fake-system")
}

/// UI-test runner: the app's own scenes and lifecycle plus `--uitest` /
/// `--selftest`. Kept out of the shipped Leds binary; run it with
/// scripts/uitest.sh. Exits 1 when any step failed.
@MainActor
final class RunnerDelegate: LedsAppDelegate {
    override func makeModel() -> AppModel {
        guard RunnerOptions.fakeSystem else { return AppModel() }
        let model = AppModel(preferences: Preferences(defaults: FakeSystem.install()))
        model.monitor.fanSource = { FakeSystem.fans.fans() }
        return model
    }

    override func didStart() {
        if SelfTest.requested {
            SelfTest.run(model: model)
        } else if UITest.requested {
            UITest.run(model: model)
        } else {
            print("usage: LedsUITests [--fake-system] --uitest [safe|dump] | --selftest")
            exit(64)
        }
    }

    override func willExit() {
        if SelfTest.failures > 0 || UITest.failures > 0 { exit(1) }
    }
}

struct LedsUITestsApp: App {
    @NSApplicationDelegateAdaptor(RunnerDelegate.self) private var delegate

    var body: some Scene {
        LedsScene(model: delegate.model)
    }
}

LedsUITestsApp.main()
