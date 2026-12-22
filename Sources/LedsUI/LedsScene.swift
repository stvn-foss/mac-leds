import AppKit
import LedsCore
import SwiftUI

/// The menu bar dropdown and Settings window, shared by the app and the
/// UI-test runner so both drive the same scenes and window ids.
public struct LedsScene: Scene {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some Scene {
        MenuBarExtra {
            DropdownContent()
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

/// Launch and quit steps shared by the app and the UI-test runner, so the
/// runner cannot drift from what the app does on start and shutdown.
@MainActor
open class LedsAppDelegate: NSObject, NSApplicationDelegate {
    public private(set) lazy var model: AppModel = makeModel()
    private var windowObservers: [NSObjectProtocol] = []

    /// The model to run; the app uses the user's settings and hardware.
    open func makeModel() -> AppModel { AppModel() }

    /// Called once the model has started.
    open func didStart() {}

    /// Called after fans are back under firmware control, before exit.
    open func willExit() {}

    public func applicationDidFinishLaunching(_ notification: Notification) {
        model.monitor.visibleViews = {
            (DropdownState.shared.panel?.isVisible ?? false, SettingsPresenter.settingsWindow?.isVisible ?? false)
        }
        // Neither panel reliably fires onAppear on reopen; sample as soon as
        // one becomes visible so it never shows groups skipped while closed.
        let events = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification]
        windowObservers = events.map { event in
            NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    let isPanel = window === DropdownState.shared.panel
                    if isPanel { DropdownState.shared.panelVisibilityChanged() }
                    guard window.isVisible, isPanel || window === SettingsPresenter.settingsWindow else { return }
                    self?.model.monitor.refreshNow()
                }
            }
        }
        model.start()
        didStart()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        // Never leave fans forced after the app is gone.
        model.fans.restoreAutoBlocking()
        willExit()
    }
}
