import AppKit
import LedsCore
import SwiftUI

/// What is using the Mac.
struct ProcessesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let monitor = model.monitor
        let byMemory = model.sortProcessesByMemory
        let top = Array((byMemory ? monitor.apps.sorted { $0.footprint > $1.footprint } : monitor.apps).prefix(5))
        SectionCard(title: "Top consumers", symbol: "list.number") {
            HStack(spacing: 6) {
                sortButton("CPU", symbol: "arrow.up.arrow.down", active: !byMemory) { model.sortProcessesByMemory = false }
                sortButton("Memory", symbol: "arrow.up.arrow.down", active: byMemory) { model.sortProcessesByMemory = true }
            }
        } content: {
            if top.isEmpty {
                Text("Reading processes…").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(top) { app in
                HStack(spacing: 6) {
                    Text(app.name).lineLimit(1).truncationMode(.middle)
                    if app.processCount > 1 {
                        Text("×\(app.processCount)").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text("\(Int(app.cpuPercent.rounded()))%").frame(width: 40, alignment: .trailing)
                    Text(memoryPercent(app.footprint, of: monitor.memory.total)).frame(width: 56, alignment: .trailing)
                }
                .font(.system(size: 10.5).monospacedDigit())
                .help("\(app.name): \(app.processCount) process(es), memory \(Format.memory(app.footprint)), disk \(Format.rate(app.diskRate))")
            }
            Button("Open Activity Monitor") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .buttonStyle(.link)
            .font(.system(size: 10))
        }
        .onAppear { model.monitor.detailedProcesses = true }
        .onDisappear { model.monitor.detailedProcesses = false }
    }

    private func sortButton(_ title: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(.borderless)
            .font(.system(size: 10, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? Color.accentColor : .secondary)
            .help("Sort by \(title.lowercased())")
    }

    private func memoryPercent(_ footprint: some BinaryInteger, of total: some BinaryInteger) -> String {
        guard total > 0 else { return "–" }
        return String(format: "%.1f%%", Double(footprint) / Double(total) * 100)
    }
}

