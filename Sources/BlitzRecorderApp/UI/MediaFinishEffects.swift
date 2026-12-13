import SwiftUI

struct MediaFinishCheck: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    @State private var burst = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                ForEach(0..<8, id: \.self) { i in
                    Capsule()
                        .fill(BlitzUI.accentHighlight)
                        .frame(width: 1.6, height: 5)
                        .offset(y: burst ? -23 : -9)
                        .rotationEffect(.degrees(Double(i) * 45))
                }
                .opacity(burst ? 0 : 1)
            }
            Circle().fill(BlitzUI.accentFill)
                .shadow(color: BlitzUI.accentGlow, radius: 7)
            Image(systemName: "checkmark").font(BlitzType.symbol(11).weight(.bold))
                .foregroundStyle(BlitzUI.onAccent)
        }
        .frame(width: 20, height: 20)
        .scaleEffect(reduceMotion || entered ? 1 : 0.45)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0.38)) { entered = true }
            withAnimation(.easeOut(duration: 0.48).delay(0.10)) { burst = true }
        }
        .accessibilityHidden(true)
    }
}

struct MediaFinishSurface<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BlitzUI.surfaceRadius, style: .continuous)
        content()
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            .frame(maxWidth: 720)
            .background {
                MediaFinishBackground().clipShape(shape)
            }
            .overlay { BlitzEdgeHighlight(cornerRadius: BlitzUI.surfaceRadius) }
            .shadow(color: BlitzUI.deepShadow, radius: 18, y: 8)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
    }
}

struct MediaFinishBackground: View {
    var body: some View {
        switch BlitzUI.finish {
        case .matte:
            BlitzUI.panelBackground
        case .satin:
            BlitzUI.panelBackground.overlay {
                LinearGradient(colors: [BlitzUI.quietFill, .clear], startPoint: .top, endPoint: .bottom)
            }
        case .glow:
            ZStack {
                Rectangle().fill(.ultraThickMaterial)
                LinearGradient(colors: [BlitzUI.raisedFillTop, .clear], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [BlitzUI.accent.opacity(0.19), .clear],
                               center: UnitPoint(x: 0.10, y: 0.1), startRadius: 0, endRadius: 248)
            }
        }
    }
}

struct MediaActivityWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { i in
                Capsule()
                    .fill(BlitzUI.accent)
                    .frame(width: 3, height: CGFloat([6, 14, 22, 12, 19, 10, 5][i]))
                    .scaleEffect(x: 1, y: raised || reduceMotion ? 1 : 0.36)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.48)
                        .repeatForever(autoreverses: true).delay(Double(i) * 0.09), value: raised)
            }
        }
        .shadow(color: BlitzUI.accentGlow, radius: 5)
        .onAppear { raised = true }
        .accessibilityHidden(true)
    }
}
