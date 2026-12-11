import LedsCore
import LedsUI
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel.makeForLaunch()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        if let dir = Snapshot.outputDirectory {
            Snapshot.run(model: model, into: dir)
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
        LedsScene(model: delegate.model)
    }
}
