import SwiftUI

struct SessionStatusText: View {
    let title: String
    let detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(BlitzType.strong)
                .foregroundStyle(BlitzUI.supportingText)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(BlitzType.footnote)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
    }
}

struct ElapsedTimeText: View {
    let isPaused: Bool
    let elapsed: String
    @Environment(\.blitzDockIsCompact) private var isCompact

    var body: some View {
        HStack(spacing: 8) {
            BlitzStatusDot(tone: isPaused ? .warning : .recording, diameter: 7)

            Text(elapsed)
                .font(BlitzType.title.monospaced())
                .monospacedDigit()
                .foregroundStyle(isPaused ? BlitzUI.secondaryText : BlitzUI.primaryText)

            if !isCompact {
                Text("Paused")
                    .font(BlitzType.footnote)
                    .foregroundStyle(BlitzUI.warning)
                    .opacity(isPaused ? 1 : 0)
                    .accessibilityHidden(!isPaused)
            }
        }
        .padding(.horizontal, isCompact ? 4 : 8)
        .frame(minHeight: 44, alignment: .leading)
        .help(isPaused ? "Paused" : "Recording")
    }
}

struct FinishingProgressStatus: View {
    let title: String
    let detail: String?
    let progress: Double?
    let percent: String
    let startedAt: Date?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(BlitzUI.accent.opacity(0.10))
                Circle().strokeBorder(BlitzUI.accent.opacity(0.23))
                MediaActivityWave().scaleEffect(0.78)
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(title).font(BlitzType.section).foregroundStyle(BlitzUI.primaryText).lineLimit(2)
                    Spacer(minLength: 0)
                    Text(percent).font(BlitzType.strong.monospacedDigit())
                        .foregroundStyle(BlitzUI.accent)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: percent)
                        .fixedSize()
                }
                BlitzTransferProgress(fraction: progress, height: 5)
                    .id(title)
                HStack(alignment: .top, spacing: 8) {
                    if let detail {
                        Text(detail).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let startedAt {
                        TimelineView(.periodic(from: startedAt, by: 1)) { context in
                            Text(ClockDuration.label(max(0, context.date.timeIntervalSince(startedAt))))
                                .monospacedDigit()
                        }
                    }
                }
                .font(BlitzType.footnote)
                .foregroundStyle(BlitzUI.secondaryText)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(width: 320)
        .help(detail ?? title)
    }
}
