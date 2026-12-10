import SwiftUI

/// The app's one slider. Every slider resets to its default (arrow button, double-click the name, or
/// right-click) and sticks to its default, its ends and any extra `stops` when dragged near them, so
/// neutral is easy to hit. Use this instead of a bare `Slider`; CI rejects bare ones in App/.
struct ResettableSlider: View {
    let title: String
    var valueLabel: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var stops: [Double] = []
    var compact = false

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, default defaultValue: Double,
         label valueLabel: String? = nil, stops: [Double] = [], compact: Bool = false) {
        self.title = title
        _value = value
        self.range = range
        self.defaultValue = defaultValue
        self.valueLabel = valueLabel
        self.stops = stops
        self.compact = compact
    }

    init(_ title: String, value: Binding<Float>, in range: ClosedRange<Float>, default defaultValue: Float,
         label valueLabel: String? = nil, stops: [Float] = [], compact: Bool = false) {
        self.init(title, value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }),
                  in: Double(range.lowerBound)...Double(range.upperBound), default: Double(defaultValue),
                  label: valueLabel, stops: stops.map(Double.init), compact: compact)
    }

    private var changed: Bool { abs(value - defaultValue) > (range.upperBound - range.lowerBound) * 0.0005 }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(title).font(compact ? .caption : .callout).lineLimit(1)
                    .onTapGesture(count: 2) { value = defaultValue }
                Spacer(minLength: 2)
                if let valueLabel {
                    Text(valueLabel).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                if changed {
                    Button { value = defaultValue } label: {
                        Image(systemName: "arrow.counterclockwise").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Reset \(title) to default")
                }
            }
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value)) },
                                  set: { value = Self.snapped($0, in: range, to: [defaultValue] + stops) }),
                   in: range)
                .controlSize(compact ? .small : .regular)
        }
        .contextMenu { Button("Reset to default") { value = defaultValue } }
    }

    /// Within 4% of the range the value sticks to a target (the default, an extra stop) or to either end.
    static func snapped<Value: BinaryFloatingPoint>(_ value: Value, in range: ClosedRange<Value>, to targets: [Value]) -> Value {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return value }
        let zone = span * 0.04
        for target in targets + [range.lowerBound, range.upperBound] where abs(value - target) < zone { return target }
        return value
    }
}
