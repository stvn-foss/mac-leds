import AppKit
import SwiftUI

/// Menu bar status item content. MenuBarExtra labels only render plain
/// Text/Image, so the multi-column layout is drawn into a template image
/// that macOS tints for light/dark menu bars.
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        let prefs = model.preferences
        if prefs.anyMenuBarMetric {
            Image(nsImage: render())
        } else {
            Image(systemName: "gauge.with.dots.needle.50percent")
        }
    }

    @MainActor
    private func render() -> NSImage {
        let renderer = ImageRenderer(content: MenuBarContent(model: model))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

private struct MenuBarContent: View {
    let model: AppModel

    var body: some View {
        let p = model.preferences
        let m = model.monitor
        HStack(spacing: 7) {
            if p.showCPU { Column(caption: "CPU", value: Format.percent(m.cpu.total), width: 26) }
            if p.showMemory { Column(caption: "RAM", value: Format.percent(m.memory.usedFraction), width: 26) }
            if p.showDisk { Column(caption: "SSD", value: Format.percent(m.disk.usedFraction), width: 26) }
            if p.showNetwork {
                VStack(alignment: .trailing, spacing: -1) {
                    Text("↑ " + Format.menuRate(m.network.upRate))
                    Text("↓ " + Format.menuRate(m.network.downRate))
                }
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .frame(width: 42, alignment: .trailing)
            }
            if p.showTemperature {
                Column(
                    caption: p.menuBarTemperature == .cpu ? "TEMP" : p.menuBarTemperature.title.uppercased().prefix(4).description,
                    value: Format.temperature(m.temperatures.groups[p.menuBarTemperature], unit: p.temperatureUnit, withUnit: false),
                    width: 26
                )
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
    let width: CGFloat

    var body: some View {
        VStack(spacing: -1) {
            Text(caption).font(.system(size: 7, weight: .semibold))
            Text(value).font(.system(size: 10.5, weight: .semibold).monospacedDigit())
        }
        .frame(minWidth: width)
    }
}
