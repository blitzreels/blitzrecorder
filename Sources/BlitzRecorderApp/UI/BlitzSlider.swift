import SwiftUI

/// The one slider: a mint fill up to a white knob, drawn the same in every window state, like the switch.
/// A range that crosses zero fills from zero, so +/- adjustments read at a glance.
struct BlitzSlider: View {
    struct Configuration {
        let title: String
        let value: Binding<Double>
        let range: ClosedRange<Double>
        let step: Double
        let valueLabel: String
        let onEditingChanged: (Bool) -> Void
    }

    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging = false
    @State private var isHovering = false

    private static let knob: CGFloat = 14
    private static let trackHeight: CGFloat = 4

    private var span: Double { configuration.range.upperBound - configuration.range.lowerBound }

    private func fraction(_ value: Double) -> CGFloat {
        guard span > 0 else { return 0 }
        return CGFloat(min(1, max(0, (value - configuration.range.lowerBound) / span)))
    }

    private var origin: Double {
        configuration.range.contains(0) && configuration.range.lowerBound < 0 ? 0 : configuration.range.lowerBound
    }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(0, geometry.size.width - Self.knob)
            let knobX = fraction(configuration.value.wrappedValue) * travel
            let fillEnd = knobX + Self.knob / 2
            let thickness: CGFloat = isDragging || isHovering ? 6 : Self.trackHeight
            let fillStart = origin == configuration.range.lowerBound ? 0 : fraction(origin) * travel + Self.knob / 2
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(BlitzUI.strongFill)
                    .frame(height: thickness)
                if origin == 0, configuration.range.lowerBound < 0 {
                    Capsule()
                        .fill(BlitzUI.supportingText)
                        .frame(width: 1, height: 12)
                        .offset(x: fillStart)
                }
                Capsule()
                    .fill(isEnabled ? BlitzUI.accent : BlitzUI.strongStroke)
                    .frame(width: abs(fillEnd - fillStart), height: thickness)
                    .offset(x: min(fillEnd, fillStart))
                Circle()
                    .fill(Color.white)
                    .overlay { Circle().strokeBorder(BlitzUI.separator, lineWidth: 0.5) }
                    .overlay { Circle().strokeBorder(BlitzUI.deepShadow.opacity(0.32), lineWidth: 1) }
                    .shadow(color: isDragging ? BlitzUI.accent.opacity(0.4) : BlitzUI.deepShadow, radius: isDragging ? 5 : 2, y: 1)
                    .frame(width: Self.knob, height: Self.knob)
                    .scaleEffect(reduceMotion ? 1 : (isDragging ? 1.12 : (isHovering ? 1.05 : 1)))
                    .offset(x: knobX)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            configuration.onEditingChanged(true)
                        }
                        let position = travel > 0 ? Double((drag.location.x - Self.knob / 2) / travel) : 0
                        set(configuration.range.lowerBound + min(1, max(0, position)) * span)
                    }
                    .onEnded { _ in
                        isDragging = false
                        configuration.onEditingChanged(false)
                    }
            )
        }
        .frame(height: 20)
        .opacity(isEnabled ? 1 : 0.4)
        .allowsHitTesting(isEnabled)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isDragging)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        .accessibilityElement()
        .accessibilityLabel(configuration.title)
        .accessibilityValue(configuration.valueLabel)
        .accessibilityAdjustableAction { direction in
            let delta = configuration.step > 0 ? configuration.step : span / 20
            configuration.onEditingChanged(true)
            switch direction {
            case .increment: set(configuration.value.wrappedValue + delta)
            case .decrement: set(configuration.value.wrappedValue - delta)
            @unknown default: break
            }
            configuration.onEditingChanged(false)
        }
    }

    private func set(_ proposed: Double) {
        let step = configuration.step
        let snapped = step > 0 ? (proposed / step).rounded() * step : proposed
        let clamped = min(configuration.range.upperBound, max(configuration.range.lowerBound, snapped))
        guard clamped != configuration.value.wrappedValue else { return }
        configuration.value.wrappedValue = clamped
    }
}
