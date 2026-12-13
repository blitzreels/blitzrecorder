import AppKit
import SwiftUI

struct ExportResultToast: View {
    @Bindable var vm: RecorderViewModel
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let successLifetime: Duration = .seconds(6)

    private var isVisible: Bool {
        !vm.isExporting && (!vm.isEditorVisible || (vm.exports.localResultProjectID != nil
            && vm.exports.localResultProjectID != vm.lastExportedProject?.id))
            && (vm.exports.lastExportSucceededURL != nil || vm.exports.lastExportError != nil)
    }

    private var dismissTaskID: String {
        "\(vm.exports.lastExportSucceededURL?.path ?? "")|\(vm.exports.lastExportError ?? "")|\(isHovering)|\(isVisible)"
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if let saved = vm.session.savedRecording, vm.lastExportedProject?.id == saved.projectID,
               vm.state == .idle, !vm.isShowingSettings {
                RecordingSavedPill(moment: saved)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
            }
            if isVisible {
                content
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isVisible)
        .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.22), value: vm.session.savedRecording)
        .task(id: vm.session.savedRecording) {
            guard let saved = vm.session.savedRecording else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, vm.session.savedRecording == saved else { return }
            vm.session.savedRecording = nil
        }
        .task(id: dismissTaskID) {
            guard isVisible, vm.exports.lastExportError == nil, !isHovering else { return }
            try? await Task.sleep(for: Self.successLifetime)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            if vm.exports.lastExportError == nil {
                MediaFinishCheck()
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(BlitzType.symbol(14)).foregroundStyle(BlitzUI.warning)
            }
            Text(vm.exports.lastExportError.map { "Export failed: " + $0 } ?? savedTitle)
                .font(BlitzType.label)
                .foregroundStyle(BlitzUI.primaryText)
                .lineLimit(2)
                .frame(maxWidth: 260, alignment: .leading)
            if let url = vm.exports.lastExportSucceededURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(vm.exports.variantExportURLs.count > 1 ? vm.exports.variantExportURLs : [url])
                }
                .blitzButton(.secondary)
                .help(url.path)
            }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .blitzButton(.quiet)
                .accessibilityLabel("Dismiss export status")
        }
        .controlSize(.small)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .capsule)
        .shadow(color: BlitzUI.deepShadow, radius: 18, y: 6)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isStaticText)
    }

    private var savedTitle: String {
        vm.exports.variantExportURLs.count > 1
            ? "Saved \(vm.exports.variantExportURLs.count) videos"
            : "Saved \(vm.exports.lastExportSucceededURL?.lastPathComponent ?? "video")"
    }

    private func dismiss() {
        vm.exports.localResultProjectID = nil
        vm.exports.lastExportSucceededURL = nil
        vm.exports.lastExportError = nil
        vm.exports.variantExportURLs = []
    }
}

struct RecordingSavedMoment: Equatable {
    let projectID: UUID
    let seconds: Int
}

struct RecordingSavedPill: View {
    let moment: RecordingSavedMoment

    var body: some View {
        HStack(spacing: 10) {
            MediaFinishCheck()
            Text("Recording saved").font(BlitzType.section).foregroundStyle(BlitzUI.primaryText)
            if moment.seconds > 0 {
                Rectangle().fill(BlitzUI.strongStroke).frame(width: 1, height: 14)
                Text(ClockDuration.elapsedLabel(moment.seconds))
                    .font(BlitzType.label.monospacedDigit()).foregroundStyle(BlitzUI.supportingText)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background {
            MediaFinishBackground().clipShape(Capsule())
        }
        .overlay { BlitzEdgeHighlight(shape: Capsule()) }
        .shadow(color: BlitzUI.deepShadow, radius: 16, y: 6)
        .accessibilityElement(children: .combine)
    }
}
