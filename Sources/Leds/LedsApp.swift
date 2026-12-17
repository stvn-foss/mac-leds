import LedsCore
import LedsUI
import SwiftUI

@MainActor
final class AppDelegate: LedsAppDelegate {
    override func didStart() {
        if let dir = Snapshot.outputDirectory {
            Snapshot.run(model: model, into: dir)
        }
    }
}

@main
struct LedsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        LedsScene(model: delegate.model)
    }
}
