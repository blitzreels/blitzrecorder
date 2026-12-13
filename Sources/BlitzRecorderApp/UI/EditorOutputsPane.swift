import SwiftUI

/// The one home for getting a video out: save a file or share a link, then everything made before.
struct EditorOutputsPane: View {
    struct History {
        let outputs: EditorOutputHistory
        /// The live link already shown by Share link, so the list does not repeat it.
        let featuredLink: URL?
        let canShareFile: Bool
        let shareFile: (URL) -> Void
        let reuseSettings: (RecordingProject.ExportRecord) -> Void
    }

    @Bindable var controller: HostedVideoShareController
    @Binding var destination: EditorExportDestination
    let summary: String
    let exportSettings: EditorExportControls
    let exportAction: EditorExportControls
    let share: HostedVideoSharePanel
    let history: History
    let handoff: BlitzReelsHandoffPanel?
    let close: () -> Void
    @State private var showsHistory = false

    var body: some View {
        VStack(spacing: 0) {
            EditorOutputsHeader(destination: $destination, summary: summary, close: close)
            if destination == .blitzReels {
                handoff
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if destination == .file { exportSettings } else { share }
                        if history.outputs.count > 0 {
                            BlitzInspectorDisclosure(configuration: .init(
                                title: "Previous exports and links", detail: String(history.outputs.count),
                                isExpanded: $showsHistory, content: { previousOutputs }
                            ))
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if destination == .file {
                    Divider()
                    exportAction.padding(.horizontal, 22).padding(.vertical, 16)
                }
            }
        }
        .frame(width: 496, height: destination == .blitzReels ? 516 : history.outputs.count > 0 ? 532 : 492)
        .background(BlitzUI.panelBackground)
        .foregroundStyle(BlitzUI.primaryText)
        .tint(BlitzUI.accent)
    }

    private var previousOutputs: some View {
        HostedVideoShareHistory(controller: controller, configuration: .init(
            links: history.outputs.links,
            featuredLink: destination == .link ? history.featuredLink : nil,
            exports: history.outputs.exports.reversed(),
            linksNote: nil, canShareFile: history.canShareFile,
            shareFile: history.shareFile, reuseSettings: history.reuseSettings
        ))
    }
}

struct EditorOutputsHeader: View {
    @Binding var destination: EditorExportDestination
    let summary: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(destination == .blitzReels ? "Send to BlitzReels" : "Export").font(BlitzType.title)
                    if destination != .blitzReels {
                        Text(summary)
                            .font(BlitzType.body.monospacedDigit())
                            .foregroundStyle(BlitzUI.secondaryText)
                    }
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .blitzButton(.quiet)
                    .controlSize(.small)
                    .accessibilityLabel("Close export")
                    .help("Close export")
                    .keyboardShortcut(.cancelAction)
            }
            BlitzSegmentedPicker(configuration: .init(
                title: "Destination", options: EditorExportDestination.allCases,
                selection: $destination, label: \.title,
                image: { $0 == .blitzReels ? BlitzReelsPitch.mark : nil },
                symbolName: \.systemImage
            ))
        }
        .padding(22)
    }
}
