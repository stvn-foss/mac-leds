import LedsCore
import SwiftUI

/// Thresholds for the advice shown under Top consumers in the popover.
struct AdviceTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.preferences
        Form {
            Section {
                ThresholdSlider(label: "Busy app above", value: $prefs.adviceCPUPercent, range: Preferences.adviceCPURange,
                                step: 10, text: "\(Int(prefs.adviceCPUPercent))% CPU")
                Picker("For at least", selection: $prefs.adviceCPUMinutes) {
                    ForEach(Preferences.adviceCPUMinutes, id: \.self) { Text(minutes($0)).tag($0) }
                }
            } header: {
                Text("CPU")
            } footer: {
                Text("100% is one full core. macOS background jobs such as Spotlight are reported as information only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Memory") {
                ThresholdSlider(label: "Swap above", value: $prefs.adviceSwapGB, range: Preferences.adviceSwapRange,
                                step: 1, text: gb(prefs.adviceSwapGB))
                ThresholdSlider(label: "App grows by", value: $prefs.adviceGrowthGB, range: Preferences.adviceGrowthRange,
                                step: 0.5, text: gb(prefs.adviceGrowthGB))
                Picker("Within", selection: $prefs.adviceGrowthMinutes) {
                    ForEach(Preferences.adviceGrowthMinutes, id: \.self) { Text(minutes($0)).tag($0) }
                }
                ThresholdSlider(label: "Virtual machine above", value: $prefs.adviceVMGB, range: Preferences.adviceVMRange,
                                step: 1, text: gb(prefs.adviceVMGB))
            }
            Section {
                ThresholdSlider(label: "One app runs more than", value: $prefs.adviceSprawlCount, range: Preferences.adviceSprawlRange,
                                step: 5, text: "\(Int(prefs.adviceSprawlCount)) processes")
            } header: {
                Text("Processes")
            } footer: {
                Text("Memory pressure advice always appears when macOS reports Warning or Critical.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func minutes(_ value: Double) -> String {
        value >= 60 ? "\(Int(value / 60)) hour" : "\(Int(value)) minutes"
    }

    private func gb(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) GB" : String(format: "%.1f GB", value)
    }
}

private struct ThresholdSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String

    var body: some View {
        LabeledContent(label) {
            HStack {
                Slider(value: $value, in: range, step: step).accessibilityLabel(label)
                Text(text).monospacedDigit().frame(width: 90, alignment: .trailing)
            }
        }
    }
}
