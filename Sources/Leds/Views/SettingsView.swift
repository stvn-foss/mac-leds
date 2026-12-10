import LedsCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SettingsTabBar(selection: $model.settingsTab)
            Divider()
            Group {
                switch model.settingsTab {
                case .general: GeneralTab()
                case .menuBar: MenuBarTab()
                case .fans: FansTab()
                case .cleanup: CleanupTab()
                case .sensors: SensorsTab()
                case .about: AboutTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .controlSize(.small)
        .font(.system(size: 12))
        .frame(width: 460, height: 560)
        .onChange(of: model.preferences.monitorAllSensors) { model.applyInterval() }
    }
}

extension SettingsTab {
    var title: String {
        switch self {
        case .general: "General"
        case .menuBar: "Menu Bar"
        case .fans: "Fans"
        case .cleanup: "Cleanup"
        case .sensors: "Sensors"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .fans: "fan"
        case .cleanup: "sparkles"
        case .sensors: "thermometer.medium"
        case .about: "info.circle"
        }
    }
}

/// Toolbar-style tabs. TabView sizes each tab to its title, so a custom bar
/// is the only way to give every tab the same width.
private struct SettingsTabBar: View {
    @Binding var selection: SettingsTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: tab.symbol).font(.system(size: 15))
                            .frame(height: 18)
                        Text(tab.title).font(.system(size: 10.5))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? Color.primary.opacity(0.08) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

// MARK: - General

private struct GeneralTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.preferences
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .accessibilityLabel("Launch at login")
                if let error = model.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Picker("Refresh every", selection: $prefs.refreshInterval) {
                    ForEach(Preferences.refreshIntervals, id: \.self) { seconds in
                        Text(seconds == 1 ? "1 second" : "\(Int(seconds)) seconds").tag(seconds)
                    }
                }
                Picker("Temperature unit", selection: $prefs.temperatureUnit) {
                    Text("Celsius (°C)").tag(TemperatureUnit.celsius)
                    Text("Fahrenheit (°F)").tag(TemperatureUnit.fahrenheit)
                }
            }
            HelperSection()
        }
        .formStyle(.grouped)
    }
}

private struct HelperSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let helper = model.helper
        Section {
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Circle().fill(helper.state == .running ? Color.green : Color.orange).frame(width: 8, height: 8)
                    Text(helper.state.title)
                }
            }
            HStack {
                Spacer()
                if helper.state == .running {
                    Button("Uninstall Helper") { Task { await helper.uninstall() } }
                } else {
                    Button(helper.state == .notInstalled ? "Install Helper…" : "Update Helper…") {
                        Task { await helper.install() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .disabled(helper.busy)
            if let error = helper.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Privileged helper")
        } footer: {
            Text("Fan control and automatic RAM cleanup need root access. The helper runs as a launch daemon, accepts only a fixed set of commands from your user account, and returns fans to automatic control if Leds stops responding.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Menu bar

private struct MenuBarTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.preferences
        Form {
            Section("Show in menu bar") {
                Toggle("CPU usage", isOn: $prefs.showCPU)
                    .accessibilityLabel("CPU usage")
                Toggle("Memory usage", isOn: $prefs.showMemory)
                    .accessibilityLabel("Memory usage")
                Toggle("Disk usage", isOn: $prefs.showDisk)
                    .accessibilityLabel("Disk usage")
                Toggle("Temperature", isOn: $prefs.showTemperature)
                    .accessibilityLabel("Temperature")
                Picker("Temperature sensor", selection: $prefs.menuBarTemperature) {
                    ForEach(TemperatureGroup.allCases) { g in
                        Text(g.title).tag(g)
                    }
                }
                .disabled(!prefs.showTemperature)
                Toggle("Network upload / download", isOn: $prefs.showNetwork)
                    .accessibilityLabel("Network upload / download")
            }
            Section("Preview") {
                HStack {
                    Spacer()
                    MenuBarLabel(model: model)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Fans

private struct FansTab: View {
    @Environment(AppModel.self) private var model

    private var triggerStatus: String {
        let p = model.preferences
        let now = Format.temperature(model.monitor.temperatures.groups[p.fanTriggerSensor], unit: p.temperatureUnit)
        if model.fanTriggerEngaged { return "\(p.fanTriggerMode.title) · \(p.fanTriggerSensor.title) \(now)" }
        return p.fanTriggerEnabled ? "Watching · \(p.fanTriggerSensor.title) \(now)" : "Off · \(p.fanTriggerSensor.title) \(now)"
    }

    var body: some View {
        @Bindable var prefs = model.preferences
        @Bindable var fans = model.fans
        let list = model.monitor.fans
        let ready = model.helper.isReady
        Form {
            if list.isEmpty {
                Section {
                    Text("This Mac has no controllable fans.").foregroundStyle(.secondary)
                }
            } else {
                Section("Current") {
                    ForEach(list) { fan in
                        LabeledContent("Fan \(fan.id + 1)") {
                            HStack(spacing: 10) {
                                UsageBar(fraction: fan.fraction, color: .teal, height: 5).frame(width: 110)
                                Text(Format.fanSpeed(fan.current)).monospacedDigit().frame(width: 76, alignment: .trailing)
                                Text(fan.isManual ? "Manual" : "Auto")
                                    .font(.caption)
                                    .foregroundStyle(fan.isManual ? .orange : .secondary)
                                    .frame(width: 44)
                            }
                        }
                    }
                    if let first = list.first {
                        LabeledContent("Range", value: "\(Int(first.minimum)) – \(Int(first.maximum)) rpm")
                    }
                }
                Section("Mode") {
                    Picker("Mode", selection: Binding(
                        get: { fans.mode },
                        set: { mode in Task { await fans.apply(mode, fans: list, boostPercent: prefs.boostValue) } }
                    )) {
                        ForEach(FanMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Boost level") {
                        HStack {
                            Slider(value: $prefs.fanBoostPercent, in: Preferences.fanBoostRange, step: 5)
                            Text("\(Int(prefs.fanBoostPercent))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                    }
                    if let first = list.first {
                        LabeledContent("Custom speed") {
                            HStack {
                                Slider(value: $fans.customRPM, in: first.minimum...first.maximum, step: 100)
                                Text(Format.rpm(fans.customRPM)).monospacedDigit().frame(width: 76, alignment: .trailing)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Apply Custom Speed") {
                                Task { await fans.apply(.custom, fans: list, boostPercent: prefs.fanBoostPercent) }
                            }
                        }
                    }
                    if let error = fans.lastError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                .disabled(!ready || fans.applying)
                Section {
                    Toggle("Speed up fans when hot", isOn: $prefs.fanTriggerEnabled)
                        .accessibilityLabel("Speed up fans when hot")
                    Picker("Sensor", selection: $prefs.fanTriggerSensor) {
                        ForEach(TemperatureGroup.allCases) { g in
                            Text(g.title).tag(g)
                        }
                    }
                    LabeledContent("At or above") {
                        HStack {
                            Slider(value: $prefs.fanTriggerThreshold, in: Preferences.fanTriggerThresholdRange, step: 1)
                            Text(Format.temperature(prefs.fanTriggerThreshold, unit: prefs.temperatureUnit))
                                .monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                    Picker("Switch to", selection: $prefs.fanTriggerMode) {
                        ForEach(Preferences.fanTriggerModes) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Now") {
                        Text(triggerStatus)
                            .foregroundStyle(model.fanTriggerEngaged ? .orange : .secondary)
                    }
                } header: {
                    Text("Temperature trigger")
                } footer: {
                    Text("Fans return to Auto once the sensor drops \(Int(AutomationRules.fanTriggerHysteresis))°C below the threshold, after at least \(Int(model.fanTriggerMinimumHold)) s. Choosing a mode yourself always takes priority.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .disabled(!ready)
                Section {
                    Text(ready
                         ? "Fans return to automatic control when you choose Auto, quit Leds, or if Leds stops responding for \(Int(HelperConstants.watchdogSeconds)) seconds."
                         : "Install the privileged helper in General to control fans.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private extension Preferences {
    var boostValue: Double { fanBoostPercent }
}

// MARK: - Cleanup

private struct CleanupTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.preferences
        let m = model.monitor.memory
        Form {
            Section("Memory") {
                LabeledContent("Cached memory") {
                    Text("\(Format.memory(m.cached)) · pressure \(m.pressure.title.lowercased())").monospacedDigit()
                }
                HStack {
                    if let result = model.memoryCleaner.lastResult {
                        Text(result).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.memoryCleaner.running ? "Freeing…" : "Free Up RAM Now") {
                        Task { await model.memoryCleaner.clean(interactive: true) }
                    }
                    .disabled(model.memoryCleaner.running)
                }
                Toggle("Clean automatically", isOn: $prefs.autoMemoryClean)
                    .accessibilityLabel("Clean memory automatically")
                    .disabled(!model.helper.isReady)
                Picker("When", selection: $prefs.autoMemoryTrigger) {
                    ForEach(MemoryTrigger.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!prefs.autoMemoryClean)
                if prefs.autoMemoryTrigger == .usage {
                    LabeledContent("Threshold") {
                        HStack {
                            Slider(value: $prefs.autoMemoryThreshold, in: Preferences.autoMemoryThresholdRange, step: 5)
                            Text("\(Int(prefs.autoMemoryThreshold))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                    }
                    .disabled(!prefs.autoMemoryClean)
                }
                Picker("At most every", selection: $prefs.autoMemoryCooldownMinutes) {
                    Text("5 minutes").tag(5.0)
                    Text("15 minutes").tag(15.0)
                    Text("30 minutes").tag(30.0)
                    Text("1 hour").tag(60.0)
                }
                .disabled(!prefs.autoMemoryClean)
                if !model.helper.isReady {
                    Text("Automatic cleanup needs the privileged helper (General tab).").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Disk") {
                DiskCleanupPanel(compact: false)
                    .task { await model.diskCleaner.scan() }
            }
            Section("Leave recent items alone") {
                ForEach((CleanupCategory.general + model.diskCleaner.installedDeveloperTools).filter(\.supportsMinimumAge)) { c in
                    Picker(c.title, selection: Binding(
                        get: { prefs.cleanupMinimumAgeDays[c] ?? 0 },
                        set: { days in
                            prefs.cleanupMinimumAgeDays[c] = days
                            // Sizes above count only what is old enough.
                            Task { await model.diskCleaner.scan() }
                        }
                    )) {
                        Text("Clean everything").tag(0.0)
                        Text("Unmodified for 3 days").tag(3.0)
                        Text("Unmodified for 1 week").tag(7.0)
                        Text("Unmodified for 2 weeks").tag(14.0)
                        Text("Unmodified for 1 month").tag(30.0)
                    }
                    .accessibilityLabel("Minimum age for \(c.title)")
                }
                Text("Applies to manual and automatic cleanup. A folder is kept when anything inside it was modified more recently; files that are only read (Xcode device support) do not count as recent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Automatic disk cleanup") {
                Toggle("Clean when free space drops below", isOn: $prefs.autoDiskClean)
                    .accessibilityLabel("Clean when free space drops below")
                LabeledContent("Free space threshold") {
                    HStack {
                        Slider(value: $prefs.autoDiskThresholdGB, in: Preferences.autoDiskThresholdRange, step: 5)
                        Text("\(Int(prefs.autoDiskThresholdGB)) GB").monospacedDigit().frame(width: 50, alignment: .trailing)
                    }
                }
                .disabled(!prefs.autoDiskClean)
                ForEach(CleanupCategory.general.filter { $0 != .trash } + model.diskCleaner.installedDeveloperTools) { c in
                    Toggle(c.title, isOn: Binding(
                        get: { prefs.autoDiskCategories.contains(c) },
                        set: { on in
                            if on { prefs.autoDiskCategories.insert(c) } else { prefs.autoDiskCategories.remove(c) }
                        }
                    ))
                    .accessibilityLabel("Automatically clean \(c.title)")
                    .disabled(!prefs.autoDiskClean)
                }
            }
            if !model.automationLog.isEmpty {
                Section("Recent automatic actions") {
                    ForEach(model.automationLog) { event in
                        LabeledContent(event.message) { Text(Format.time(event.date)).foregroundStyle(.secondary) }
                            .font(.caption)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sensors

private struct SensorsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.preferences
        let t = model.monitor.temperatures
        let unit = model.preferences.temperatureUnit
        Form {
            Section("Summary") {
                ForEach(TemperatureGroup.allCases) { g in
                    LabeledContent(g.title) {
                        Text(Format.temperature(t.groups[g], unit: unit))
                            .monospacedDigit()
                            .foregroundStyle(Level.color(forCelsius: t.groups[g]))
                    }
                }
                if let peak = t.cpuMax {
                    LabeledContent("CPU hottest core") { Text(Format.temperature(peak, unit: unit)).monospacedDigit() }
                }
            }
            Section {
                Toggle("Monitor all sensors", isOn: $prefs.monitorAllSensors)
                    .accessibilityLabel("Monitor all sensors")
                if prefs.monitorAllSensors {
                    if t.sensors.isEmpty {
                        Text("Reading…").foregroundStyle(.secondary)
                    }
                    ForEach(t.sensors, id: \.name) { s in
                        LabeledContent(s.name) { Text(Format.temperature(s.value, unit: unit)).monospacedDigit() }
                            .font(.system(size: 11))
                    }
                }
            } header: {
                Text(prefs.monitorAllSensors ? "All sensors (\(t.sensors.count))" : "All sensors")
            } footer: {
                Text("Off by default to save battery: only the sensors behind the summary are read. Turn on to read every sensor on each refresh.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
