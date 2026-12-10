import AppKit
import LedsCore
import SwiftUI

/// What is using the Mac, and what the advisor suggests about it.
struct ProcessesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let monitor = model.monitor
        let byMemory = model.sortProcessesByMemory
        let top = Array((byMemory ? monitor.apps.sorted { $0.footprint > $1.footprint } : monitor.apps).prefix(5))
        SectionCard(title: "Top consumers", symbol: "list.number") {
            Button(byMemory ? "By memory" : "By CPU") { model.sortProcessesByMemory.toggle() }
                .buttonStyle(.borderless)
                .font(.system(size: 10))
                .help("Switch between sorting by CPU and by memory")
        } content: {
            ForEach(monitor.advice) { AdviceRow(advice: $0, bundlePath: bundlePath(of: $0.app)) }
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
                    Text(Format.memory(app.footprint)).frame(width: 56, alignment: .trailing)
                }
                .font(.system(size: 10.5).monospacedDigit())
                .help("\(app.name): \(app.processCount) process(es), disk \(Format.rate(app.diskRate))")
            }
            if !monitor.processesIncludeSystem && !top.isEmpty {
                Text("System processes are hidden. Install the helper (Settings › General) to include them.")
                    .font(.system(size: 9.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

    private func bundlePath(of name: String?) -> String? {
        guard let name else { return nil }
        return model.monitor.apps.first { $0.name == name }?.bundlePath
    }
}

private struct AdviceRow: View {
    let advice: Advice
    let bundlePath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(advice.finding).fontWeight(.semibold)
            }
            Text(advice.suggestion).foregroundStyle(.secondary)
            if let app = runningApp, advice.kind != .systemIndexing {
                HStack(spacing: 10) {
                    // terminate() asks the app to quit normally, so it can
                    // prompt to save; Leds never kills anything on its own.
                    Button("Quit \(advice.app ?? "app")") { app.terminate() }
                    if let url = app.bundleURL {
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                .buttonStyle(.link)
            }
        }
        .font(.system(size: 10))
        .fixedSize(horizontal: false, vertical: true)
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
    }

    /// The app's main process, found by bundle path because the advice may
    /// name a helper pid that NSRunningApplication does not list.
    private var runningApp: NSRunningApplication? {
        guard let bundlePath else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == bundlePath }
    }

    private var symbol: String {
        switch advice.severity {
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch advice.severity {
        case .info: .blue
        case .warning: .orange
        case .critical: .red
        }
    }
}
