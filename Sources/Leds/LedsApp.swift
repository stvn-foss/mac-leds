import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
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

        Window("Leds Settings", id: "settings") {
            SettingsView()
                .environment(delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}
