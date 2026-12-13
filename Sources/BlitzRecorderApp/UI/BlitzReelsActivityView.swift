import SwiftUI

struct BlitzReelsActivity {
    struct Steps: Equatable {
        let includesExport: Bool
        let current: Int

        var labels: [String] { [includesExport ? "Export" : "Prepare", "Upload", "Save"] }

        init(phase: BlitzReelsHandoffPhase, includesExport: Bool, hasUploadedLayers: Bool) {
            self.includesExport = includesExport
            switch phase {
            case .saving, .sent: current = 2
            case .uploading: current = 1
            case .preparing: current = includesExport || hasUploadedLayers ? 1 : 0
            default: current = 0
            }
        }
    }

    let title: String
    let detail: String
    let fraction: Double?
    let steps: Steps?
}

struct BlitzReelsActivityView: View {
    let activity: BlitzReelsActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    if let fraction = activity.fraction {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(BlitzType.monogram(36).monospacedDigit())
                            .contentTransition(.numericText(value: fraction))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: (fraction * 100).rounded())
                            .accessibilityHidden(true)
                    }
                    Text(activity.title)
                        .font(activity.fraction == nil ? BlitzType.title : BlitzType.headline)
                        .lineLimit(2)
                    Text(activity.detail)
                        .font(BlitzType.body)
                        .foregroundStyle(BlitzUI.supportingText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(activity.detail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                BlitzReelsOrbit()
                    .frame(width: 92, height: 92)
                    .accessibilityHidden(true)
            }
            BlitzTransferProgress(fraction: activity.fraction, height: 8)
                .id(activity.steps?.current)
            if let steps = activity.steps {
                HStack(spacing: 12) {
                    ForEach(steps.labels.indices, id: \.self) { index in
                        if index != 0 {
                            Rectangle().fill(BlitzUI.panelStroke).frame(height: 1)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: index < steps.current ? "checkmark.circle.fill" : "\(index + 1).circle")
                                .font(BlitzType.symbol(15))
                                .foregroundStyle(index <= steps.current ? BlitzUI.accent : BlitzUI.secondaryText)
                            Text(steps.labels[index]).font(BlitzType.label)
                                .foregroundStyle(index == steps.current ? BlitzUI.primaryText : BlitzUI.secondaryText)
                        }
                        .fixedSize()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(steps.current + 1) of 3, \(steps.labels[steps.current])")
            }
        }
        .padding(18)
        .background {
            ZStack {
                BlitzUI.quietFill
                if BlitzUI.finish == .glow {
                    RadialGradient(colors: [BlitzUI.accent.opacity(0.16), .clear],
                                   center: .init(x: 0.86, y: 0.34), startRadius: 0, endRadius: 150)
                }
            }
        }
        .clipShape(.rect(cornerRadius: BlitzUI.surfaceRadius))
        .overlay {
            RoundedRectangle(cornerRadius: BlitzUI.surfaceRadius, style: .continuous)
                .strokeBorder(BlitzUI.panelStroke)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct BlitzReelsOrbit: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(BlitzUI.accent.opacity(0.18))
            Circle().stroke(BlitzUI.accent.opacity(0.25), style: .init(lineWidth: 3, dash: [1, 4]))
                .padding(8)
            if !reduceMotion {
                ZStack {
                    Circle().trim(from: 0.72, to: 1)
                        .stroke(AngularGradient(colors: [.clear, BlitzUI.accent], center: .center,
                                                startAngle: .degrees(259), endAngle: .degrees(360)), lineWidth: 1.5)
                    Circle().fill(BlitzUI.accent).frame(width: 6, height: 6)
                        .shadow(color: BlitzUI.finish == .glow ? BlitzUI.accent : .clear, radius: 5)
                        .offset(x: 46)
                }
                .rotationEffect(.degrees(spinning ? 320 : -40))
                .onAppear {
                    withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { spinning = true }
                }
                .onDisappear { spinning = false }
            }
            Circle().fill(BlitzUI.panelBackground).padding(16)
                .overlay { Circle().stroke(BlitzUI.finish == .glow ? BlitzUI.accentGlow : BlitzUI.panelStroke).padding(16) }
                .shadow(color: BlitzUI.accentGlow, radius: 12)
            if let mark = BlitzReelsPitch.mark {
                mark.resizable().scaledToFit().frame(width: 34).offset(x: -2, y: 1)
            } else {
                Image(systemName: "arrow.up").font(BlitzType.largeTitle).foregroundStyle(BlitzUI.accent)
            }
        }
    }
}
