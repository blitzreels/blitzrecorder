import SwiftUI

struct BlitzTransferProgress: View {
    let fraction: Double?
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var value: Double? {
        fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(BlitzUI.primaryText.opacity(0.10))
                if let value {
                    Capsule()
                        .fill(barFill)
                        .frame(width: width * value)
                        .overlay(alignment: .leading) {
                            if !reduceMotion && BlitzUI.finish != .matte && value > 0 && value < 1 {
                                Sweep(color: BlitzUI.onMediaStroke, width: width)
                                    .frame(width: width)
                            }
                        }
                        .clipShape(Capsule())
                        .shadow(color: BlitzUI.accentGlow, radius: height * 0.65)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: value)
                } else if reduceMotion {
                    Capsule().strokeBorder(BlitzUI.accent, style: .init(lineWidth: height / 2, dash: [4, 3]))
                } else {
                    Sweep(color: BlitzUI.accent, width: width).clipShape(Capsule())
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(value.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "In progress")
    }

    private var barFill: AnyShapeStyle {
        guard BlitzUI.finish == .glow else { return BlitzUI.accentFill }
        return AnyShapeStyle(LinearGradient(colors: [BlitzUI.accent, BlitzUI.accentHighlight],
                                            startPoint: .leading, endPoint: .trailing))
    }

    private struct Sweep: View {
        let color: Color
        let width: CGFloat
        @State private var trailing = false

        var body: some View {
            LinearGradient(colors: [.clear, color, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: width * 0.48)
                .offset(x: width * (trailing ? 0.75 : -0.75))
                .frame(maxWidth: .infinity)
                .onAppear {
                    withAnimation(.linear(duration: 1.65).repeatForever(autoreverses: false)) { trailing = true }
                }
        }
    }
}
