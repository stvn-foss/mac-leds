import LedsCore
@testable import LedsUI
import AppKit
import SwiftUI

/// UI-test runner: the app's own scenes plus `--uitest` / `--selftest`.
/// Kept out of the shipped Leds binary; run it with scripts/uitest.sh.
@MainActor
final class RunnerDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.makeForLaunch()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        if SelfTest.requested {
            SelfTest.run(model: model)
        } else if UITest.requested {
            UITest.run(model: model)
        } else {
            print("usage: LedsUITests --uitest [safe|dump] | --selftest")
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.fans.restoreAutoBlocking()
    }
}

struct LedsUITestsApp: App {
    @NSApplicationDelegateAdaptor(RunnerDelegate.self) private var delegate

    var body: some Scene {
        LedsScene(model: delegate.model)
    }
}

LedsUITestsApp.main()
