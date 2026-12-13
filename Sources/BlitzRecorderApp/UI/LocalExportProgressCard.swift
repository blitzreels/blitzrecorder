import SwiftUI

struct LocalExportProgressCard: View {
    let export: LocalVideoExport
    let state: EditorExportState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MediaFinishSurface {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    preview.frame(width: 174, height: 106)
                    VStack(alignment: .leading, spacing: 9) {
                        heading
                        settings
                        meter
                    }
                }.frame(minWidth: 520)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        preview.frame(width: 86, height: 54)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.exportStage).font(BlitzType.strong).foregroundStyle(BlitzUI.accent)
                            percentage
                        }
                        Spacer(minLength: 0)
                        minimize
                    }
                    settings
                    meter
                }
            }
        }
    }

    private var preview: some View {
        ExportMoviePoster(image: export.frame.map { Image(decorative: $0, scale: 1) }, duration: nil)
            .accessibilityHidden(true)
    }

    private var heading: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(state.exportStage)
                    .font(BlitzType.strong)
                    .foregroundStyle(BlitzUI.accent)
                    .lineLimit(2)
                Text(export.details.title)
                    .font(BlitzType.headline)
                    .foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            percentage
            minimize
        }
    }

    private var percentage: some View {
        Text(state.totalProgress, format: .percent.precision(.fractionLength(0)))
            .font(BlitzType.monogram(28).monospacedDigit())
            .foregroundStyle(BlitzUI.primaryText)
            .contentTransition(.numericText(value: state.totalProgress))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: (state.totalProgress * 100).rounded())
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var minimize: some View {
        Button { export.minimized = true } label: { Image(systemName: "minus") }
            .blitzButton(.quiet).controlSize(.small)
            .help("Minimize export and keep editing")
            .accessibilityLabel("Minimize export")
    }

    private var settings: some View {
        Text(export.summary)
            .font(BlitzType.label.monospacedDigit())
            .foregroundStyle(BlitzUI.supportingText)
            .lineLimit(2)
    }

    private var meter: some View {
        let fraction = state.totalProgress
        return VStack(spacing: 10) {
            BlitzTransferProgress(fraction: fraction, height: 7)
            TimelineView(.periodic(from: export.started, by: 1)) { context in
                let seconds = max(0, context.date.timeIntervalSince(export.started))
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                    Text("\(ClockDuration.label(seconds)) elapsed")
                    Spacer(minLength: 0)
                    Text(LocalExportTiming(fraction: fraction, elapsed: seconds).status)
                        .foregroundStyle(BlitzUI.supportingText)
                }
                .font(BlitzType.numeric)
                .foregroundStyle(BlitzUI.secondaryText)
            }
        }
    }
}

struct LocalExportSidebarItem: View {
    let export: LocalVideoExport
    let state: EditorExportState
    let restore: () -> Void

    var body: some View {
        Button(action: restore) {
            VStack(spacing: 3) {
                ProgressView(value: state.totalProgress).progressViewStyle(.circular)
                Text(state.totalProgress, format: .percent.precision(.fractionLength(0)))
                    .font(BlitzType.captionEmphasis).monospacedDigit()
            }
        }
        .blitzButton(.quiet)
        .controlSize(.small)
        .help("\(state.exportStage) · \(export.details.title)")
        .accessibilityLabel("Show export progress")
        .accessibilityValue(Text(state.totalProgress, format: .percent))
    }
}

extension RecorderViewModel {
    var showsExportCard: Bool {
        guard let local = exports.localExport else { return false }
        return isEditorVisible && lastExportedProject?.id == local.details.projectID && !local.minimized
    }

    func restoreLocalExport() {
        guard let local = exports.localExport else { return }
        local.minimized = false
        if lastExportedProject?.id == local.details.projectID {
            if !isEditorVisible { showSidebarDestination(.editor) }
        } else if let entry = recentProjects.first(where: { $0.id == local.details.projectID }) {
            openProject(entry)
        }
    }
}
