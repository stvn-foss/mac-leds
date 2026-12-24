import LedsCore
import SwiftUI

public struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        VStack(spacing: 6) {
            header
            CPUSection()
            MemorySection()
            DiskSection()
            NetworkSection()
            SensorsSection()
            ProcessesSection()
            QuickActions()
        }
        .padding(10)
        .frame(width: 300)
        .background(HostWindowReader { window in
            // A detached update reports nil; keep the last real host window.
            if let window { SettingsPresenter.dropdownWindow = window }
        })
        .onAppear {
            model.helper.refresh()
            model.monitor.refreshNow()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Mac Leds").font(.system(size: 12, weight: .bold))
            Text(Host.current().localizedName ?? "").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button {
                SettingsPresenter.show(dismiss: dismiss, openWindow: openWindow)
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Quit Mac Leds")
            .accessibilityLabel("Quit Mac Leds")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .padding(.horizontal, 2)
    }
}

private struct CPUSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cpu = model.monitor.cpu
        SectionCard(title: "CPU", symbol: "cpu") {
            Text(Format.percent(cpu.total)).font(.system(size: 12, weight: .semibold).monospacedDigit())
        } content: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    UsageBar(fraction: cpu.total, height: 5)
                    HStack(spacing: 8) {
                        Stat(label: "User", value: Format.percent(cpu.user))
                        Stat(label: "Sys", value: Format.percent(cpu.system))
                        Stat(label: "Load", value: String(format: "%.1f", cpu.load1))
                    }
                }
                Sparkline(values: model.monitor.cpuHistory.values, maxValue: 1)
                    .frame(width: 72, height: 22)
            }
            if !cpu.perCore.isEmpty {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(cpu.perCore.enumerated()), id: \.offset) { _, v in
                        GeometryReader { geo in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Level.color(forFraction: v))
                                    .frame(height: max(1.5, geo.size.height * v))
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.06)))
                    }
                }
                .frame(height: 10)
                .help("Per-core usage")
            }
        }
    }
}

private struct MemorySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.monitor.memory
        let total = Double(max(m.total, 1))
        SectionCard(title: "Memory", symbol: "memorychip") {
            Chip(text: m.pressure.title, color: m.pressure == .normal ? .green : (m.pressure == .warning ? .orange : .red))
            Text("\(Format.memory(m.used)) / \(Format.memory(m.total))")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        } content: {
            StackedBar(segments: [
                .init(fraction: Double(m.app) / total, color: .blue),
                .init(fraction: Double(m.wired) / total, color: .orange),
                .init(fraction: Double(m.compressed) / total, color: .purple),
                .init(fraction: Double(m.cached) / total, color: .gray.opacity(0.5)),
            ], height: 5)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                GridRow {
                    Stat(label: "App", value: Format.memory(m.app), color: .blue)
                    Stat(label: "Wired", value: Format.memory(m.wired), color: .orange)
                    Stat(label: "Comp.", value: Format.memory(m.compressed), color: .purple)
                }
                GridRow {
                    Stat(label: "Cache", value: Format.memory(m.cached), color: .gray.opacity(0.5))
                    Stat(label: "Free", value: Format.memory(m.free))
                    Stat(label: "Swap", value: Format.memory(m.swapUsed))
                }
            }
        }
    }
}

private struct DiskSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let d = model.monitor.disk
        SectionCard(title: "Disk", symbol: "internaldrive") {
            Text("\(Format.file(d.available)) free")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        } content: {
            UsageBar(fraction: d.usedFraction, height: 5)
            HStack(spacing: 8) {
                Stat(label: "Used", value: "\(Format.file(d.used)) / \(Format.file(d.total))")
                Spacer(minLength: 0)
                Stat(label: "R", value: Format.rate(d.readRate))
                Stat(label: "W", value: Format.rate(d.writeRate))
            }
        }
    }
}

private struct NetworkSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let n = model.monitor.network
        let peak = max(model.monitor.downHistory.values.max() ?? 0, model.monitor.upHistory.values.max() ?? 0, 1)
        SectionCard(title: "Network", symbol: "network") {
            Text("Σ ↓\(Format.file(n.totalDown)) ↑\(Format.file(n.totalUp))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Traffic since boot on \(n.interfaces.joined(separator: ", "))")
        } content: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(Format.rate(n.downRate), systemImage: "arrow.down").foregroundStyle(.blue)
                    Label(Format.rate(n.upRate), systemImage: "arrow.up").foregroundStyle(.pink)
                }
                .labelStyle(CompactLabelStyle())
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(width: 92, alignment: .leading)
                ZStack {
                    Sparkline(values: model.monitor.downHistory.values, maxValue: peak, color: .blue)
                    Sparkline(values: model.monitor.upHistory.values, maxValue: peak, color: .pink)
                }
                .frame(height: 24)
            }
        }
    }
}

/// Icon and title with a tight 3 pt gap.
private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9, weight: .bold))
            configuration.title
        }
    }
}

private struct SensorsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let t = model.monitor.temperatures
        let unit = model.preferences.temperatureUnit
        let groups = TemperatureGroup.allCases.filter { t.groups[$0] != nil }
        SectionCard(title: "Sensors", symbol: "thermometer.medium") {
            if let maxCPU = t.cpuMax {
                Text("CPU peak \(Format.temperature(maxCPU, unit: unit))").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        } content: {
            if groups.isEmpty {
                Text(model.monitor.smcAvailable ? "Reading sensors…" : "Sensors unavailable on this Mac")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    ForEach(groups) { g in
                        VStack(spacing: 0) {
                            Text(g == .soc ? "SoC" : g.title).font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(Format.temperature(t.groups[g], unit: unit, withUnit: false))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Level.color(forCelsius: t.groups[g]))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.05)))
                    }
                }
            }
            ForEach(model.monitor.fans) { fan in
                HStack(spacing: 6) {
                    Image(systemName: "fan").font(.system(size: 9)).foregroundStyle(.secondary)
                    Text("Fan \(fan.id + 1)").font(.system(size: 10)).frame(width: 34, alignment: .leading)
                    UsageBar(fraction: fan.fraction, color: .teal, height: 4)
                    Text(Format.fanSpeed(fan.current))
                        .font(.system(size: 10).monospacedDigit())
                        .frame(width: 62, alignment: .trailing)
                }
            }
        }
    }
}

private struct QuickActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let helperReady = model.helper.isReady
        SectionCard(title: "Quick actions", symbol: "bolt") {
            if !helperReady {
                Text("Helper: \(model.helper.state.title)").font(.system(size: 10)).foregroundStyle(.orange)
            }
        } content: {
            if !model.monitor.fans.isEmpty {
                fanControl(helperReady: helperReady)
            }
            HStack(spacing: 6) {
                Button {
                    Task { await model.memoryCleaner.clean(interactive: true) }
                } label: {
                    actionLabel(model.memoryCleaner.running ? "Freeing…" : "Free up RAM", symbol: "memorychip")
                }
                .disabled(model.memoryCleaner.running)

                Button {
                    model.showCleanupInPopover.toggle()
                    if model.showCleanupInPopover { Task { await model.diskCleaner.scan() } }
                } label: {
                    actionLabel("Clean disk", symbol: model.showCleanupInPopover ? "chevron.up" : "internaldrive")
                }
            }
            .controlSize(.small)
            if model.showCleanupInPopover {
                DiskCleanupPanel(compact: true)
            }
            if let status = statusMessage {
                Text(status).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusMessage: String? {
        model.fans.lastError ?? model.memoryCleaner.lastResult
    }

    @ViewBuilder
    private func fanControl(helperReady: Bool) -> some View {
        let externallyControlled = model.fans.mode == .auto && model.monitor.fans.contains { $0.isManual }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Fans").font(.system(size: 10)).foregroundStyle(.secondary)
                Picker("Fans", selection: Binding(
                    get: { model.fans.mode == .custom ? .auto : model.fans.mode },
                    set: { mode in
                        Task { await model.fans.apply(mode, fans: model.monitor.fans, boostPercent: model.preferences.fanBoostPercent) }
                    }
                )) {
                    ForEach([FanMode.auto, .boost, .max]) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .disabled(!helperReady || model.fans.applying)
            }
            if model.fans.applying {
                Text("Applying… the system can take up to 10 s to hand over the fans.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if model.fanTriggerEngaged {
                Text("\(model.preferences.fanTriggerMode.title) by temperature trigger (\(model.preferences.fanTriggerSensor.title) ≥ \(Format.temperature(model.preferences.fanTriggerThreshold, unit: model.preferences.temperatureUnit)))")
                    .font(.system(size: 10)).foregroundStyle(.orange)
            }
                        if externallyControlled {
                Text("Fans are in manual mode, set by another app.").font(.system(size: 10)).foregroundStyle(.orange)
            }
        }
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 11))
            .frame(maxWidth: .infinity)
    }
}

/// Category list with sizes and a Clean button; shared by popover and settings.
struct DiskCleanupPanel: View {
    @Environment(AppModel.self) private var model
    var compact: Bool

    var body: some View {
        let cleaner = model.diskCleaner
        let tools = cleaner.installedDeveloperTools
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            ForEach(CleanupCategory.general) { row($0) }
            if !tools.isEmpty {
                Text("Developer tools")
                    .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.top, compact ? 3 : 6)
                ForEach(tools) { row($0) }
            }
            HStack {
                if let result = cleaner.lastResult {
                    Text(result).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button(cleaner.cleaning ? "Cleaning…" : "Clean \(Format.file(cleaner.selectedBytes))") {
                    Task {
                        await cleaner.clean(cleaner.selection)
                        model.monitor.refreshDiskCapacity()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(compact ? .small : .regular)
                .disabled(cleaner.cleaning || cleaner.scanning || cleaner.selection.isEmpty)
            }
        }
        .padding(.top, 2)
    }

    private func row(_ category: CleanupCategory) -> some View {
        @Bindable var cleaner = model.diskCleaner
        let scan = cleaner.scans[category]
        return Toggle(isOn: Binding(
            get: { cleaner.selection.contains(category) },
            set: { on in
                if on { cleaner.selection.insert(category) } else { cleaner.selection.remove(category) }
            }
        )) {
            HStack {
                Image(systemName: category.symbol).frame(width: 16).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(category.title)
                    if !compact {
                        Text(detail(category)).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(sizeText(scan, category: category))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: compact ? 10.5 : 11))
        }
        .toggleStyle(.checkbox)
        .controlSize(compact ? .small : .regular)
        .help(detail(category))
        .accessibilityLabel(category.title)
    }

    /// The category's description plus its age limit, when one is set.
    private func detail(_ category: CleanupCategory) -> String {
        let age = model.preferences.minimumAge(for: category)
        return age == .none ? category.detail : "\(category.detail) · unmodified for \(age.span)"
    }

    private func sizeText(_ scan: CategoryScan?, category: CleanupCategory) -> String {
        if model.diskCleaner.scanning && scan == nil { return "Scanning…" }
        guard let scan else { return "—" }
        // The tool decides what goes; the freed size shows after a clean.
        if !scan.sized { return "Unknown" }
        if !scan.readable && scan.bytes == 0 {
            switch category {
            case .trash: return "via Finder"
            case .docker: return "Not running"
            case .pnpm: return "No store"
            default: return "No access"
            }
        }
        return Format.file(scan.bytes)
    }
}
