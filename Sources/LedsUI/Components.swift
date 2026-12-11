import LedsCore
import SwiftUI

/// Color ramp shared by bars and temperature chips.
enum Level {
    static func color(forFraction f: Double) -> Color {
        switch f {
        case ..<0.6: return .accentColor
        case ..<0.85: return .orange
        default: return .red
        }
    }

    static func color(forCelsius c: Double?) -> Color {
        guard let c else { return .secondary }
        switch c {
        case ..<60: return .green
        case ..<80: return .orange
        default: return .red
        }
    }
}

struct UsageBar: View {
    var fraction: Double
    var color: Color? = nil
    var height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(color ?? Level.color(forFraction: fraction))
                    .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
                    .opacity(fraction > 0.001 ? 1 : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.25), value: fraction)
    }
}

/// Segmented bar for memory composition.
struct StackedBar: View {
    struct Segment: Identifiable {
        let id: UUID
        let fraction: Double
        let color: Color

        init(fraction: Double, color: Color) {
            id = UUID()
            self.fraction = fraction
            self.color = color
        }
    }

    var segments: [Segment]
    var height: CGFloat

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(segments) { s in
                    Rectangle().fill(s.color).frame(width: max(0, geo.size.width * s.fraction))
                }
                Spacer(minLength: 0)
            }
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: height)
    }
}

struct Sparkline: View {
    var values: [Double]
    /// Fixed upper bound (e.g. 1 for percentages); nil scales to the data.
    var maxValue: Double?
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            let upper = max(maxValue ?? (values.max() ?? 1), 0.0001)
            let step = values.count > 1 ? geo.size.width / CGFloat(values.count - 1) : 0
            let points = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(min(v, upper) / upper)))
            }
            ZStack {
                if points.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: points[0].x, y: geo.size.height))
                        points.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: points[points.count - 1].x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(color.opacity(0.15))
                    Path { p in
                        p.move(to: points[0])
                        points.dropFirst().forEach { p.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                }
            }
        }
    }
}

/// Card used for each section of the popover.
struct SectionCard<Content: View, Accessory: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 4)
                accessory
            }
            content
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

/// Small "label value" pair used in detail rows.
struct Stat: View {
    let label: String
    let value: String
    var color: Color? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let color {
                Circle().fill(color).frame(width: 5, height: 5)
            }
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 10))
        .lineLimit(1)
    }
}

struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}
