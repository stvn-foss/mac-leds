import LedsCore
import AppKit
import SwiftUI

/// Opens the Settings window from the dropdown: closes the dropdown, then
/// brings Settings to the front. Leds is an accessory app that is not the
/// active app while its menu bar panel is open, so `openWindow` alone leaves
/// the window behind whatever app was frontmost.
@MainActor
public enum SettingsPresenter {
    static let windowTitle = "Mac Leds Settings"
    static let windowID = "settings"

    /// The window hosting the dropdown, recorded by `HostWindowReader`.
    public static weak var dropdownWindow: NSWindow?

    public static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.title == windowTitle }
    }

    static func show(dismiss: DismissAction, openWindow: OpenWindowAction) {
        dismiss()
        // `dismiss` closes the real MenuBarExtra panel; hide the hosting window
        // directly too in case it is still on screen.
        dropdownWindow?.orderOut(nil)
        openWindow(id: windowID)
        bringToFront()
    }

    /// The window may be created on the next run-loop turn, so retry briefly.
    static func bringToFront(attempt: Int = 0) {
        guard let window = settingsWindow else {
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { bringToFront(attempt: attempt + 1) }
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

/// Reports the NSWindow a SwiftUI view is hosted in.
struct HostWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(view.window) }
    }
}
