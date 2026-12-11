import LedsCore
import SwiftUI

/// The menu bar dropdown and Settings window, shared by the app and the
/// UI-test runner so both drive the same scenes and window ids.
public struct LedsScene: Scene {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window(SettingsPresenter.windowTitle, id: SettingsPresenter.windowID) {
            SettingsView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

public extension AppModel {
    /// The user's model, or with LEDS_FAKE_SYSTEM=1 one wired to the
    /// simulated helper, fans and scratch settings.
    static func makeForLaunch() -> AppModel {
        guard FakeSystem.requested else { return AppModel() }
        let model = AppModel(preferences: Preferences(defaults: FakeSystem.install()))
        model.monitor.fanSource = { FakeSystem.fans.fans() }
        return model
    }
}
