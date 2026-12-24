import AppKit
import LedsCore
import LedsTestSupport
import LedsUI
import SwiftUI

/// `Leds --uitest` shows the real dropdown and Settings views in windows and
/// operates their controls through the app's own accessibility tree — the
/// interface VoiceOver uses to press buttons and pick segments — so control
/// wiring is exercised as a user would use it, without the Accessibility
/// permission an external tool would need. `--uitest dump` prints the tree.
@MainActor
enum UITest {
    static var requested: Bool { CommandLine.arguments.contains("--uitest") }
    /// `--uitest safe` skips steps with effects outside the app: the launch-at-login
    /// toggle and Free up RAM without the helper (which shows an admin prompt).
    static var safe: Bool { CommandLine.arguments.contains("safe") }
    private(set) static var failures = 0
    private static var windows: [NSWindow] = []

    private static func report(_ ok: Bool, _ name: String, _ detail: String) {
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL") \(name): \(detail)")
        fflush(stdout)
    }

    private static func wait(_ timeout: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return condition()
    }

    private static func show<V: View>(_ view: V, title: String, at origin: NSPoint, autoSize: Bool = true) -> NSWindow {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: host.fittingSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        window.contentView = host
        window.setContentSize(host.fittingSize)
        if !autoSize { host.sizingOptions = [] }
        window.orderFrontRegardless()
        windows.append(window)
        return window
    }

    // MARK: Accessibility tree (public AX API against this process)

    private static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private static func children(of e: AXUIElement) -> [AXUIElement] {
        (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func describe(_ e: AXUIElement) -> (role: String, label: String) {
        let role = attr(e, kAXRoleAttribute) as? String ?? "?"
        let parts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }
        return (role, parts.filter { !$0.isEmpty }.joined(separator: " | "))
    }

    private static func all(_ root: AXUIElement, depth: Int = 0) -> [AXUIElement] {
        guard depth < 60 else { return [] }
        return [root] + children(of: root).flatMap { all($0, depth: depth + 1) }
    }

    /// AX element for one of this app's windows, matched by title.
    private static func axWindow(_ window: NSWindow) -> AXUIElement? {
        let app = AXUIElementCreateApplication(getpid())
        return (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first { (attr($0, kAXTitleAttribute) as? String) == window.title }
    }

    static func dump(_ e: AXUIElement, depth: Int = 0) {
        let d = describe(e)
        if d.role != "AXGroup" || !d.label.isEmpty { print(String(repeating: "  ", count: depth) + "\(d.role) \(d.label)") }
        for c in children(of: e) { dump(c, depth: depth + 1) }
    }

    private static func find(_ window: NSWindow, role: String, _ text: String) -> AXUIElement? {
        guard let root = axWindow(window) else { return nil }
        return all(root).first { describe($0).role == role && describe($0).label.localizedCaseInsensitiveContains(text) }
    }

    @discardableResult
    private static func press(_ window: NSWindow, role: NSAccessibility.Role, _ text: String) -> Bool {
        guard let el = find(window, role: role.rawValue, text) else {
            print("  (no \(role.rawValue) matching \"\(text)\")")
            return false
        }
        return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    // MARK: Run

    static func run(model: AppModel) {
        Task { @MainActor in
            NSApp.setActivationPolicy(.accessory)
            let m = model.monitor
            _ = await wait(10) { model.helper.state != .unknown && !m.fans.isEmpty }
            let popover = show(PopoverView().environment(model), title: "UITest Dropdown", at: NSPoint(x: 80, y: 80))
            try? await Task.sleep(for: .seconds(1))

            if CommandLine.arguments.contains("dump") {
                model.settingsTab = .general
                let settings = show(SettingsView().environment(model), title: "UITest Settings", at: NSPoint(x: 460, y: 80))
                try? await Task.sleep(for: .seconds(1))
                for w in [popover, settings] { if let ax = axWindow(w) { dump(ax) } }
                NSApp.terminate(nil)
                return
            }

            await dropdownMountsOnlyWhileOpen(model: model)
            await dropdownShrinksAfterCollapse(model: model)
            await menuBarLabelUpdates(model: model)
            if model.helper.isReady {
                await dropdownFans(popover, model: model)
            } else {
                await dropdownFansWithoutHelper(popover, model: model)
            }
            if safe && !model.helper.isReady {
                print("SKIP dropdown Free up RAM: helper not installed, would show an admin prompt (safe mode)")
            } else {
                await dropdownRAM(popover, model: model)
            }
            await dropdownDisk(popover, model: model)
            await settingsControls(model: model)
            await settingsTabsAndOptions(model: model)
            await settingsButton(popover)
            if RunnerOptions.fakeSystem { await fakeSystemFlows(model: model) }
            // Last: its extra dropdown window replaces the one SettingsPresenter hides.
            await withoutHelper(model: model)

            print("UITEST \(failures == 0 ? "OK" : "FAILED (\(failures))")")
            fflush(stdout)
            quitButton(popover)
        }
    }

    private static func dropdownFans(_ w: NSWindow, model: AppModel) async {
        let m = model.monitor
        guard let fan = m.fans.first, model.helper.isReady else {
            report(false, "dropdown fans", "helper not ready or no fans")
            return
        }
        let boostTarget = fan.minimum + (fan.maximum - fan.minimum) * model.preferences.fanBoostPercent / 100
        for (label, mode, target) in [("Boost", FanMode.boost, boostTarget), ("Max", .max, fan.maximum)] {
            let pressed = press(w, role: .radioButton, label)
            let ok = await wait(25) { model.fans.mode == mode && m.fans.allSatisfy { $0.isManual && abs($0.current - target) < 150 } }
            report(pressed && ok, "dropdown Fans → \(label)",
                   m.fans.map { "fan\($0.id) \(Int($0.current)) rpm manual=\($0.isManual)" }.joined(separator: ", "))
        }
        let pressed = press(w, role: .radioButton, "Auto")
        let ok = await wait(15) { model.fans.mode == .auto && m.fans.allSatisfy { !$0.isManual } }
        report(pressed && ok, "dropdown Fans → Auto", m.fans.map { "fan\($0.id) manual=\($0.isManual)" }.joined(separator: ", "))
    }

    private static func dropdownRAM(_ w: NSWindow, model: AppModel) async {
        let before = model.memoryCleaner.lastRun
        let pressed = press(w, role: .button, "Free up RAM")
        let ok = await wait(60) { model.memoryCleaner.lastRun != before && !model.memoryCleaner.running }
        report(pressed && ok, "dropdown Free up RAM", model.memoryCleaner.lastResult ?? "no result")
    }

    private static func dropdownDisk(_ w: NSWindow, model: AppModel) async {
        let pressed = press(w, role: .button, "Clean disk")
        let opened = await wait(5) { model.showCleanupInPopover }
        let scanned = await wait(30) { !model.diskCleaner.scanning && !model.diskCleaner.scans.isEmpty }
        // The menu bar panel grows with its content; mirror that here.
        if let host = w.contentView { w.setContentSize(host.fittingSize) }
        try? await Task.sleep(for: .milliseconds(800))
        let checkbox = find(w, role: NSAccessibility.Role.checkBox.rawValue, "App caches") != nil
        report(pressed && opened && scanned && checkbox, "dropdown Clean disk opens panel",
               "categories: " + CleanupCategory.allCases.map { "\($0.title)=\(model.diskCleaner.scans[$0].map { Format.file($0.bytes) } ?? "-")" }.joined(separator: ", "))

        guard let root = ProcessInfo.processInfo.environment["LEDS_CLEANUP_ROOT"] else {
            print("SKIP dropdown Clean button: LEDS_CLEANUP_ROOT not set (would delete real caches)")
            return
        }
        // Untick Logs so the test also proves the checkboxes drive the selection.
        press(w, role: .checkBox, "Logs")
        let unticked = await wait(3) { !model.diskCleaner.selection.contains(.logs) }
        let logs = URL(fileURLWithPath: root).appending(path: "Library/Logs")
        let caches = URL(fileURLWithPath: root).appending(path: "Library/Caches")
        // The action button reads "Clean <size>"; "Clean disk" is the panel toggle.
        let cleanButton = axWindow(w).flatMap { root in
            all(root).first {
                let d = describe($0)
                return d.role == "AXButton" && d.label.hasPrefix("Clean ") && d.label != "Clean disk"
            }
        }
        let cleanPressed = cleanButton.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
        let done = await wait(30) { model.diskCleaner.lastRun != nil && !model.diskCleaner.cleaning }
        let cachesLeft = (try? FileManager.default.contentsOfDirectory(atPath: caches.path))?.count ?? -1
        let logsLeft = (try? FileManager.default.contentsOfDirectory(atPath: logs.path))?.count ?? -1
        report(unticked && cleanPressed && done && cachesLeft == 0 && logsLeft > 0, "dropdown Clean (Logs unticked)",
               "\(model.diskCleaner.lastResult ?? "-"); caches left \(cachesLeft), logs left \(logsLeft)")
        press(w, role: .checkBox, "Logs") // restore default selection

        // Developer tools: only tools with folders present are listed, and
        // ticking one cleans that tool alone.
        let base = URL(fileURLWithPath: root)
        let derived = base.appending(path: "Library/Developer/Xcode/DerivedData")
        let npm = base.appending(path: ".npm/_cacache")
        let tools = model.diskCleaner.installedDeveloperTools
        let xcodeRow = find(w, role: NSAccessibility.Role.checkBox.rawValue, "Xcode") != nil
        let gradleRow = find(w, role: NSAccessibility.Role.checkBox.rawValue, "Gradle") != nil
        report(tools == [.xcode, .npm] && xcodeRow && !gradleRow, "dropdown lists installed developer tools",
               "listed: \(tools.map(\.title)); Xcode row \(xcodeRow), Gradle row \(gradleRow); Docker \(model.diskCleaner.scans[.docker]?.installed == true ? "found" : "skipped in test mode")")
        press(w, role: .checkBox, "Xcode")
        let ticked = await wait(3) { model.diskCleaner.selection.contains(.xcode) }
        let previous = model.diskCleaner.lastRun
        let devButton = axWindow(w).flatMap { root in
            all(root).first {
                let d = describe($0)
                return d.role == "AXButton" && d.label.hasPrefix("Clean ") && d.label != "Clean disk"
            }
        }
        let devPressed = devButton.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
        let devDone = await wait(30) { model.diskCleaner.lastRun != previous && !model.diskCleaner.cleaning }
        let derivedLeft = (try? FileManager.default.contentsOfDirectory(atPath: derived.path))?.count ?? -1
        let npmLeft = (try? FileManager.default.contentsOfDirectory(atPath: npm.path))?.count ?? -1
        report(ticked && devPressed && devDone && derivedLeft == 0 && npmLeft > 0, "dropdown Clean Xcode only",
               "\(model.diskCleaner.lastResult ?? "-"); DerivedData left \(derivedLeft), npm left \(npmLeft)")
        press(w, role: .checkBox, "Xcode") // restore default selection
        press(w, role: .button, "Clean disk") // collapse
    }

    /// The real status item's image must change as samples arrive.
    private static func menuBarLabelUpdates(model: AppModel) async {
        func statusButton(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            if let b = view as? NSStatusBarButton { return b }
            return view.subviews.lazy.compactMap { statusButton(in: $0) }.first
        }
        func currentImage() -> Data? {
            NSApp.windows.filter { $0.className == "NSStatusBarWindow" }
                .lazy.compactMap { statusButton(in: $0.contentView)?.image?.tiffRepresentation }.first
        }
        let first = currentImage()
        let firstValues = MenuBarSnapshot(model: model)
        var changes = 0
        var last = first
        let deadline = Date().addingTimeInterval(16)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(1))
            let now = currentImage()
            if now != nil, now != last { changes += 1; last = now }
        }
        let latest = MenuBarSnapshot(model: model)
        report(first != nil && changes >= 2, "menu bar label updates",
               "image changed \(changes)× in 16 s; CPU \(firstValues.cpu ?? "-") → \(latest.cpu ?? "-"), ↓ \(firstValues.down ?? "-") → \(latest.down ?? "-")")
    }

    /// Hosts the MenuBarExtra content in a window and orders it in and out as
    /// the panel does. The real panel cannot be opened from here: macOS draws
    /// the status item in another process and ignores synthetic clicks.
    private static func dropdownMountsOnlyWhileOpen(model: AppModel) async {
        let state = DropdownState.shared
        let w = show(DropdownContent().environment(model), title: "UITest Dropdown Panel", at: NSPoint(x: 900, y: 80))
        func hasContent() -> Bool { find(w, role: "AXButton", "Quit Mac Leds") != nil }
        let first = await wait(3) { state.panel === w && hasContent() }
        w.orderOut(nil)
        let closed = await wait(3) { !state.isOpen }
        w.orderFrontRegardless()
        let reopened = await wait(3) { state.isOpen && hasContent() }
        let allGroups = await wait(3) { model.monitor.temperatures.groups[.battery] != nil }
        w.orderOut(nil)
        let closedAgain = await wait(3) { !state.isOpen }
        report(first && closed && reopened && allGroups && closedAgain, "dropdown content is mounted only while open",
               "first \(first), closed \(closed), reopened \(reopened), all groups \(allGroups), closed again \(closedAgain)")
    }

    /// The panel must follow its content back down when "Clean disk" collapses.
    /// Automatic window sizing is off, as the real panel does not shrink itself.
    private static func dropdownShrinksAfterCollapse(model: AppModel) async {
        let state = DropdownState.shared
        let w = show(DropdownContent().environment(model), title: "UITest Dropdown Resize", at: NSPoint(x: 900, y: 80), autoSize: false)
        _ = await wait(3) { state.panel === w && state.isOpen }
        try? await Task.sleep(for: .seconds(1))
        let before = w.frame
        model.showCleanupInPopover = true
        let grew = await wait(3) { w.frame.height > before.height + 40 }
        let expanded = w.frame
        model.showCleanupInPopover = false
        let shrank = await wait(3) { abs(w.frame.height - before.height) < 2 }
        let after = w.frame
        w.orderOut(nil)
        _ = await wait(3) { !state.isOpen }
        report(grew && shrank && abs(after.maxY - expanded.maxY) < 2, "dropdown shrinks after collapsing Clean disk",
               "height \(before.height) → \(expanded.height) → \(after.height); top \(expanded.maxY) → \(after.maxY)")
    }

    /// Pressing the gear must hide the dropdown and put Settings in front.
    private static func settingsButton(_ dropdown: NSWindow) async {
        dropdown.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        // Both this window and the real (hidden) menu bar panel host a
        // PopoverView, and each records itself on every refresh; in the app
        // only the panel exists. Pin the window under test.
        SettingsPresenter.dropdownWindow = dropdown
        let pressed = press(dropdown, role: .button, "Settings")
        let shown = await wait(5) {
            guard let s = SettingsPresenter.settingsWindow else { return false }
            return s.isVisible && s.isKeyWindow
        }
        let front = NSApp.orderedWindows.first { $0.isVisible && $0.className != "NSStatusBarWindow" }
        report(pressed && shown && !dropdown.isVisible && front === SettingsPresenter.settingsWindow,
               "dropdown Settings button",
               "dropdown visible=\(dropdown.isVisible), Settings key=\(SettingsPresenter.settingsWindow?.isKeyWindow ?? false), front window='\(front?.title ?? "-")'")
    }

    private static func settingsControls(model: AppModel) async {
        let p = model.preferences
        let w = show(SettingsView().environment(model), title: "UITest Settings", at: NSPoint(x: 460, y: 80))
        try? await Task.sleep(for: .seconds(1))
        let tab = press(w, role: .button, "Menu Bar")
        let onTab = await wait(3) { model.settingsTab == .menuBar }
        report(tab && onTab, "Settings › tab bar", "pressed Menu Bar tab → \(model.settingsTab)")
        try? await Task.sleep(for: .seconds(1))

        let order = axWindow(w).map { root in
            all(root).map(describe).filter { $0.role == "AXCheckBox" }.map(\.label)
        } ?? []
        let expected = ["CPU usage", "Memory usage", "Disk usage", "Temperature", "Network upload / download"]
        report(order == expected, "Settings › Menu Bar order matches the menu bar", order.joined(separator: ", "))

        let showDiskBefore = p.showDisk
        let toggled = press(w, role: .checkBox, "Disk usage")
        let changed = await wait(3) { p.showDisk != showDiskBefore }
        press(w, role: .checkBox, "Disk usage")
        let restored = await wait(3) { p.showDisk == showDiskBefore }
        report(toggled && changed && restored, "Settings › Menu Bar › Disk usage toggle", "flipped and restored to \(showDiskBefore)")

        press(w, role: .button, "General")
        try? await Task.sleep(for: .seconds(1))
        if safe {
            print("SKIP Settings › General › Launch at login toggle: changes login items (safe mode)")
        } else {
            await launchAtLoginToggle(w, model: model)
        }

        press(w, role: .button, "Cleanup")
        try? await Task.sleep(for: .seconds(2))
        let autoBefore = p.autoDiskClean
        let autoPressed = press(w, role: .checkBox, "Clean when free space drops below")
        let autoChanged = await wait(3) { p.autoDiskClean != autoBefore }
        press(w, role: .checkBox, "Clean when free space drops below")
        let autoBack = await wait(3) { p.autoDiskClean == autoBefore }
        report(autoPressed && autoChanged && autoBack, "Settings › Cleanup › auto disk toggle", "flipped and restored to \(autoBefore)")

        press(w, role: .button, "Fans")
        try? await Task.sleep(for: .seconds(1))
        let triggerBefore = p.fanTriggerEnabled
        let triggerPressed = press(w, role: .checkBox, "Speed up fans when hot")
        let triggerChanged = await wait(3) { p.fanTriggerEnabled != triggerBefore }
        press(w, role: .checkBox, "Speed up fans when hot")
        let triggerBack = await wait(3) { p.fanTriggerEnabled == triggerBefore }
        report(triggerPressed && triggerChanged && triggerBack, "Settings › Fans › temperature trigger toggle",
               "flipped and restored to \(triggerBefore)")

        press(w, role: .button, "Sensors")
        try? await Task.sleep(for: .seconds(1))
        let allBefore = p.monitorAllSensors
        let summaryOnly = !model.monitor.includeAllSensors && model.monitor.temperatures.sensors.isEmpty
        let sensorsPressed = press(w, role: .checkBox, "Monitor all sensors")
        let listed = await wait(15) { model.monitor.includeAllSensors && !model.monitor.temperatures.sensors.isEmpty }
        let count = model.monitor.temperatures.sensors.count
        press(w, role: .checkBox, "Monitor all sensors")
        let stopped = await wait(15) { !model.monitor.includeAllSensors && model.monitor.temperatures.sensors.isEmpty }
        report(!allBefore && summaryOnly && sensorsPressed && listed && stopped, "Settings › Sensors › Monitor all sensors",
               "default off with summary only; on → \(count) sensors read; off → summary only again")
    }

    private static func launchAtLoginToggle(_ w: NSWindow, model: AppModel) async {
        let wasOn = model.launchAtLogin
        let pressed = press(w, role: .checkBox, "Launch at login")
        let flipped = await wait(5) { model.launchAtLogin != wasOn }
        let statusWhileOn = model.launchAtLogin
        press(w, role: .checkBox, "Launch at login")
        let back = await wait(5) { model.launchAtLogin == wasOn }
        report(pressed && flipped && back, "Settings › General › Launch at login toggle",
               "turned \(statusWhileOn ? "on" : "off") then back to \(wasOn ? "on" : "off")\(model.launchAtLoginError.map { " error: \($0)" } ?? "")")
    }

    /// Without the helper every fan mode must fail visibly and leave the mode on Auto.
    private static func dropdownFansWithoutHelper(_ w: NSWindow, model: AppModel) async {
        let pressed = press(w, role: .radioButton, "Boost")
        let errored = await wait(5) { model.fans.lastError != nil }
        report(pressed && errored && model.fans.mode == .auto, "dropdown Fans → Boost without helper",
               model.fans.lastError ?? "no error")
    }

    /// Visits every Settings tab through the tab bar and exercises options that
    /// only touch this app's preferences, restoring each one.
    private static func settingsTabsAndOptions(model: AppModel) async {
        let p = model.preferences
        let w = show(SettingsView().environment(model), title: "UITest Settings Options", at: NSPoint(x: 520, y: 120))
        try? await Task.sleep(for: .seconds(1))

        var visited: [SettingsTab] = []
        let tabs: [(String, SettingsTab)] = [("Fans", .fans), ("Cleanup", .cleanup), ("Sensors", .sensors), ("Menu Bar", .menuBar), ("General", .general)]
        for (label, tab) in tabs {
            press(w, role: .button, label)
            if await wait(3, until: { model.settingsTab == tab }) { visited.append(tab) }
        }
        report(visited.count == tabs.count, "Settings › every tab opens", visited.map(\.rawValue).joined(separator: ", "))

        press(w, role: .button, "Fans")
        try? await Task.sleep(for: .seconds(1))
        if !model.monitor.fans.isEmpty, !model.helper.isReady {
            model.fans.lastError = nil
            let applied = press(w, role: .button, "Apply Custom Speed")
            let errored = await wait(5) { model.fans.lastError != nil }
            report(applied && errored && model.fans.mode == .auto, "Settings › Fans › Apply Custom Speed without helper",
                   model.fans.lastError ?? "no error")
        }

        press(w, role: .button, "Cleanup")
        try? await Task.sleep(for: .seconds(1))
        let memBefore = p.autoMemoryClean
        let memPressed = press(w, role: .checkBox, "Clean memory automatically")
        let memChanged = await wait(3) { p.autoMemoryClean != memBefore }
        press(w, role: .checkBox, "Clean memory automatically")
        let memBack = await wait(3) { p.autoMemoryClean == memBefore }
        report(memPressed && memChanged && memBack, "Settings › Cleanup › automatic memory toggle",
               "flipped and restored to \(memBefore)")

        // Category toggles are disabled until automatic disk cleanup is on.
        let autoDiskBefore = p.autoDiskClean
        if !autoDiskBefore { press(w, role: .checkBox, "Clean when free space drops below") }
        _ = await wait(3) { p.autoDiskClean }
        // Let SwiftUI re-render so the category toggles become enabled.
        try? await Task.sleep(for: .milliseconds(500))
        let categoriesBefore = p.autoDiskCategories
        let logsPressed = press(w, role: .checkBox, "Automatically clean Logs")
        let logsChanged = await wait(3) { p.autoDiskCategories != categoriesBefore }
        press(w, role: .checkBox, "Automatically clean Logs")
        let logsBack = await wait(3) { p.autoDiskCategories == categoriesBefore }
        if !autoDiskBefore { press(w, role: .checkBox, "Clean when free space drops below") }
        _ = await wait(3) { p.autoDiskClean == autoDiskBefore }
        report(logsPressed && logsChanged && logsBack, "Settings › Cleanup › automatic Logs category",
               "toggled and restored: \(categoriesBefore.map(\.rawValue).sorted())")

        // One age picker per category that takes an age; a pop-up's menu
        // tracks the mouse, so the choice itself is made through the model.
        let popUp = NSAccessibility.Role.popUpButton.rawValue
        let logsPicker = find(w, role: popUp, "Minimum age for Logs") != nil
        let trashPicker = find(w, role: popUp, "Minimum age for Trash") != nil
        let agesBefore = p.cleanupMinimumAges
        p.cleanupMinimumAges[.logs] = .weeks2
        let picked = await wait(3) { find(w, role: popUp, "Unmodified for 2 weeks") != nil }
        // The Disk row above carries the limit in its tooltip.
        let rowHelp = { find(w, role: NSAccessibility.Role.checkBox.rawValue, "Logs").flatMap { attr($0, kAXHelpAttribute) as? String } }
        let described = await wait(3) { rowHelp() == "~/Library/Logs · unmodified for 2 weeks" }
        p.cleanupMinimumAges = agesBefore
        let restored = await wait(3) { find(w, role: popUp, "Unmodified for 2 weeks") == nil && rowHelp() == "~/Library/Logs" }
        report(logsPicker && !trashPicker && picked && described && restored, "Settings › Cleanup › minimum age pickers",
               "Logs picker \(logsPicker), Trash picker \(trashPicker), shows choice \(picked), row detail \(described), restored \(restored)")
        w.close()
    }

    /// The dropdown's Quit button ends the run.
    private static func quitButton(_ dropdown: NSWindow) {
        dropdown.orderFrontRegardless()
        if !press(dropdown, role: .button, "Quit Mac Leds") { NSApp.terminate(nil) }
    }

    /// Points the app at a missing helper socket and checks the states a Mac
    /// without the helper shows. Nothing here can raise an admin prompt.
    private static func withoutHelper(model: AppModel) async {
        let p = model.preferences
        setenv("LEDS_HELPER_SOCKET", "/tmp/leds-uitest-no-helper.sock", 1)
        // In fake-system runs the helper is in-process: cut that link too.
        let transport = SystemHooks.helperTransport
        if transport != nil { SystemHooks.helperTransport = { _, _ in throw HelperError.notRunning } }
        defer {
            unsetenv("LEDS_HELPER_SOCKET")
            SystemHooks.helperTransport = transport
            model.helper.refresh()
        }
        model.helper.refresh()
        let missing = await wait(5) { model.helper.state == .notInstalled }

        let dropdown = show(PopoverView().environment(model), title: "UITest Dropdown No Helper", at: NSPoint(x: 120, y: 140))
        try? await Task.sleep(for: .seconds(1))
        let notice = find(dropdown, role: "AXStaticText", "Helper: Not installed") != nil
        report(missing && notice, "dropdown shows a missing helper", "state \(model.helper.state.title)")
        dropdown.close()

        model.settingsTab = .general
        let w = show(SettingsView().environment(model), title: "UITest Settings No Helper", at: NSPoint(x: 560, y: 140))
        try? await Task.sleep(for: .seconds(1))
        let installShown = find(w, role: "AXButton", "Install Helper") != nil
        // Only press Install when no helper is bundled: then it reports the
        // missing file. With a bundled helper it would ask for a password.
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/MacOS/LedsHelper")
        if RunnerOptions.fakeSystem {
            // The fake AppleScript runner accepts the install script without a prompt.
            model.helper.lastError = nil
            let pressed = press(w, role: .button, "Install Helper")
            let ran = await wait(5) { FakeSystem.scripts.last?.contains("launchctl bootstrap system") == true }
            report(installShown && pressed && ran && model.helper.lastError == nil, "Settings › General › Install Helper (fake system)",
                   FakeSystem.scripts.last.map { String($0.prefix(60)) } ?? "no script")
        } else if FileManager.default.isExecutableFile(atPath: bundled.path) {
            print("SKIP Settings › General › Install Helper: bundled helper present, would show an admin prompt")
            report(installShown, "Settings › General › Install Helper button", "shown")
        } else {
            model.helper.lastError = nil
            press(w, role: .button, "Install Helper")
            let errored = await wait(5) { model.helper.lastError?.contains("missing") == true }
            let errorShown = await wait(3) { find(w, role: "AXStaticText", "missing from the app bundle") != nil }
            report(installShown && errored && errorShown, "Settings › General › Install Helper without a bundled helper",
                   model.helper.lastError ?? "no error")
            model.helper.lastError = nil
        }

        let triggerBefore = p.autoMemoryTrigger
        p.autoMemoryTrigger = .usage
        model.log("UI test automation event")
        press(w, role: .button, "Cleanup")
        try? await Task.sleep(for: .seconds(1))
        let slider = find(w, role: "AXStaticText", "Threshold") != nil
        let helperNote = find(w, role: "AXStaticText", "needs the privileged helper") != nil
        let logRow = find(w, role: "AXStaticText", "UI test automation event") != nil
        p.autoMemoryTrigger = triggerBefore
        report(slider && helperNote && logRow, "Settings › Cleanup › usage threshold, helper note and automation log",
               "slider \(slider), note \(helperNote), log row \(logRow)")
        w.close()

        // With every metric hidden the menu bar falls back to the app icon.
        let shown = (p.showCPU, p.showMemory, p.showDisk, p.showNetwork, p.showTemperature)
        p.showCPU = false; p.showMemory = false; p.showDisk = false; p.showNetwork = false; p.showTemperature = false
        let label = show(MenuBarLabel(model: model).padding(4), title: "UITest Menu Bar Empty", at: NSPoint(x: 80, y: 600))
        try? await Task.sleep(for: .milliseconds(500))
        let iconOnly = MenuBarSnapshot(model: model).isEmpty
        (p.showCPU, p.showMemory, p.showDisk, p.showNetwork, p.showTemperature) = shown
        report(iconOnly, "menu bar label falls back to the app icon", "all metrics hidden, then restored")
        label.close()
    }

    /// Controls that act outside the app, pressed only against the fake system:
    /// Uninstall Helper, Free Up RAM Now in Settings, and the temperature
    /// trigger driving the simulated fans.
    private static func fakeSystemFlows(model: AppModel) async {
        let p = model.preferences
        model.settingsTab = .general
        let w = show(SettingsView().environment(model), title: "UITest Settings Fake System", at: NSPoint(x: 600, y: 160))
        try? await Task.sleep(for: .seconds(1))
        let uninstalled = press(w, role: .button, "Uninstall Helper")
        let removed = await wait(5) { FakeSystem.scripts.last?.contains("/bin/rm -f") == true }
        report(uninstalled && removed, "Settings › General › Uninstall Helper (fake system)",
               FakeSystem.scripts.last.map { String($0.prefix(60)) } ?? "no script")
        _ = await wait(5) { model.helper.isReady }

        press(w, role: .button, "Cleanup")
        try? await Task.sleep(for: .seconds(1))
        let before = model.memoryCleaner.lastRun
        let freed = press(w, role: .button, "Free Up RAM Now")
        let done = await wait(10) { model.memoryCleaner.lastRun != before && !model.memoryCleaner.running }
        report(freed && done, "Settings › Cleanup › Free Up RAM Now (fake system)", model.memoryCleaner.lastResult ?? "no result")
        w.close()

        let saved = (p.fanTriggerEnabled, p.fanTriggerThreshold)
        let savedHold = model.fanTriggerMinimumHold
        model.fanTriggerMinimumHold = 0
        p.fanTriggerThreshold = 1
        p.fanTriggerEnabled = true
        let dropdown = show(PopoverView().environment(model), title: "UITest Dropdown Fake System", at: NSPoint(x: 160, y: 180))
        let engaged = await wait(20) { model.fanTriggerEngaged }
        let banner = await wait(5) { find(dropdown, role: "AXStaticText", "by temperature trigger") != nil }
        (p.fanTriggerEnabled, p.fanTriggerThreshold) = saved
        let released = await wait(20) { !model.fanTriggerEngaged && model.fans.mode == .auto }
        model.fanTriggerMinimumHold = savedHold
        report(engaged && banner && released, "dropdown shows the temperature trigger (fake system)",
               "engaged \(engaged), banner \(banner), released \(released)")
        dropdown.close()
    }
}
