import LedsCore
import AppKit
import SwiftUI

/// `Leds --snapshot <dir>` renders the popover, menu bar label and each
/// settings tab to PNG files after a few samples, then quits. Used to
/// review layout without screen-recording permission.
@MainActor
public enum Snapshot {
    public static var outputDirectory: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    public static func run(model: AppModel, into dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Offscreen renders never fire onAppear; sample processes every
        // tick so the top-consumers list has CPU deltas by render time.
        model.monitor.detailedProcesses = true
        model.monitor.forceFullTemperatures = true
        Task { @MainActor in
            await model.diskCleaner.scan()
            try? await Task.sleep(for: .seconds(4))
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = appearance == .aqua ? "light" : "dark"
                render(PopoverView().environment(model), size: nil, appearance: appearance, to: dir.appending(path: "popover-\(suffix).png"))
            }
            model.showCleanupInPopover = true
            render(PopoverView().environment(model), size: nil, appearance: .aqua, to: dir.appending(path: "popover-cleanup.png"))
            model.showCleanupInPopover = false
            render(MenuBarLabel(model: model).padding(4), size: nil, appearance: .aqua, to: dir.appending(path: "menubar.png"))
            let tabs: [SettingsTab] = [.general, .menuBar, .fans, .cleanup, .sensors, .about]
            for tab in tabs {
                model.settingsTab = tab
                try? await Task.sleep(for: .seconds(tab == .sensors ? 3 : 0.3))
                render(SettingsView().environment(model), size: NSSize(width: 460, height: 560), appearance: .aqua, to: dir.appending(path: "settings-\(tab.rawValue).png"))
            }
            NSApp.terminate(nil)
        }
    }

    private static func render<V: View>(_ view: V, size: NSSize?, appearance: NSAppearance.Name, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: appearance)
        let fitting = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: fitting), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = appearance == .aqua ? .windowBackgroundColor : NSColor(white: 0.16, alpha: 1)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: fitting)
        host.layoutSubtreeIfNeeded()
        host.display()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        rep.size = host.bounds.size
        // Paint the window background first so transparent regions are readable.
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            window.backgroundColor.setFill()
            host.bounds.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
