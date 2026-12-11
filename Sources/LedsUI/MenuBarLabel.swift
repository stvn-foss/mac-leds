import AppKit
import LedsCore
import SwiftUI

/// The values shown in the menu bar, already formatted.
public struct MenuBarSnapshot: Equatable {
    public internal(set) var cpu: String?
    public internal(set) var memory: String?
    public internal(set) var disk: String?
    public internal(set) var up: String?
    public internal(set) var down: String?
    public internal(set) var temperatureCaption: String?
    public internal(set) var temperature: String?

    public var isEmpty: Bool { cpu == nil && memory == nil && disk == nil && up == nil && temperature == nil }

    /// Reading every value here, inside the label's `body`, is what registers
    /// the observation dependencies. `ImageRenderer` evaluates its content
    /// outside that tracking, so values read only there never trigger a redraw.
    @MainActor
    public init(model: AppModel) {
        let p = model.preferences
        let m = model.monitor
        if p.showCPU { cpu = Format.percent(m.cpu.total) }
        if p.showMemory { memory = Format.percent(m.memory.usedFraction) }
        if p.showDisk { disk = Format.percent(m.disk.usedFraction) }
        if p.showNetwork {
            up = Format.menuRate(m.network.upRate)
            down = Format.menuRate(m.network.downRate)
        }
        if p.showTemperature {
            temperatureCaption = p.menuBarTemperature == .cpu ? "TEMP" : String(p.menuBarTemperature.title.uppercased().prefix(4))
            temperature = Format.temperature(m.temperatures.groups[p.menuBarTemperature], unit: p.temperatureUnit, withUnit: false)
        }
    }
}

/// Menu bar status item content. MenuBarExtra labels only render plain
/// Text/Image, so the multi-column layout is drawn into a template image
/// that macOS tints for light/dark menu bars.
public struct MenuBarLabel: View {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        let snapshot = MenuBarSnapshot(model: model)
        if snapshot.isEmpty {
            Image(systemName: "gauge.with.dots.needle.50percent")
        } else {
            Image(nsImage: Self.render(snapshot))
        }
    }

    @MainActor
    static func render(_ snapshot: MenuBarSnapshot) -> NSImage {
        let renderer = ImageRenderer(content: MenuBarContent(s: snapshot))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

private struct MenuBarContent: View {
    let s: MenuBarSnapshot

    var body: some View {
        HStack(spacing: 5) {
            if let cpu = s.cpu { Column(caption: "CPU", value: cpu) }
            if let memory = s.memory { Column(caption: "RAM", value: memory) }
            if let disk = s.disk { Column(caption: "SSD", value: disk) }
            if let caption = s.temperatureCaption, let value = s.temperature {
                Column(caption: caption, value: value)
            }
            // Network goes last: its width varies the most, so it should not
            // push the fixed-width columns around.
            if let up = s.up, let down = s.down {
                // Same two-tier type as the other items: upload in caption
                // size, download (usually the larger figure) in value size.
                // Leading-aligned so the gap to the previous item stays the
                // same 5 pt; the fixed width ("↓ 999K" at most) absorbs
                // changing digits on the right, at the status item's edge.
                VStack(alignment: .leading, spacing: -2) {
                    Text("↑ " + up).font(.system(size: 6.5, weight: .semibold).monospacedDigit())
                    Text("↓ " + down).font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
                .frame(width: 36, alignment: .leading)
                .padding(.leading, 2)
            }
        }
        .foregroundStyle(.black)
        .frame(height: 22)
        .fixedSize()
    }
}

private struct Column: View {
    let caption: String
    let value: String
    var width: CGFloat = 24

    var body: some View {
        VStack(spacing: -2) {
            Text(caption).font(.system(size: 6.5, weight: .semibold))
            Text(value).font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        // Fixed width keeps neighbours still as digits change (9% → 10%).
        .frame(width: width)
    }
}
