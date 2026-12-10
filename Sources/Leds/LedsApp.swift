import LedsCore
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel = {
        guard FakeSystem.requested else { return AppModel() }
        let model = AppModel(preferences: Preferences(defaults: FakeSystem.install()))
        model.monitor.fanSource = { FakeSystem.fans.fans() }
        return model
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        if let dir = Snapshot.outputDirectory {
            Snapshot.run(model: model, into: dir)
        } else if SelfTest.requested {
            SelfTest.run(model: model)
        } else if UITest.requested {
            UITest.run(model: model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Never leave fans forced after the app is gone.
        model.fans.restoreAutoBlocking()
    }
}

@main
struct LedsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Mac Leds Settings", id: "settings") {
            SettingsView()
                .environment(delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}
