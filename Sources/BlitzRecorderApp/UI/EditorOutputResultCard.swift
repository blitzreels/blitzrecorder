import AppKit
import AVFoundation
import SwiftUI

/// What the editor just finished making, shown on the canvas until dismissed so the result and its place on
/// disk or on the web are never missed.
enum EditorOutputResult: Hashable {
    case exported(files: [URL])
    case exportFailed(String)
    case shared(link: URL, file: URL?)
    case shareFailed(String)
}

struct EditorOutputResultCard: View {
    struct Configuration {
        let result: EditorOutputResult
        let canShare: Bool
        let share: (URL) -> Void
        let sendToBlitzReels: (URL) -> Void
        let showSharing: () -> Void
        let dismiss: () -> Void
    }

    let configuration: Configuration
    @State private var metadata = RecordingFileMetadata.empty
    @State private var copyFeedback = BlitzCopyFeedback.idle
    @State private var selectedFile: URL?
    @State private var videoSummary: String?


    private var file: URL? {
        switch configuration.result {
        case .exported(let files): selectedFile.flatMap { files.contains($0) ? $0 : nil } ?? files.first
        case .shared(_, let file): file
        case .exportFailed, .shareFailed: nil
        }
    }

    var body: some View {
        Group {
            if case .exported(let files) = configuration.result, let file {
                MediaFinishSurface {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 20) {
                            poster(file).frame(width: 174, height: 106)
                            VStack(alignment: .leading, spacing: 12) {
                                exportedHeader(files)
                                HStack(spacing: 7) {
                                    playbackActions(file)
                                    shareActions(file)
                                }.fixedSize().controlSize(.small)
                            }
                        }.frame(minWidth: 585)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 14) {
                                poster(file).frame(width: 94, height: 64)
                                exportedHeader(files)
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    playbackActions(file)
                                    shareActions(file)
                                }.fixedSize()
                                VStack(alignment: .leading, spacing: 7) {
                                    playbackActions(file)
                                    shareActions(file)
                                }
                            }.controlSize(.small)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        header(compact: false).frame(minWidth: 450)
                        header(compact: true)
                    }
                    actions.controlSize(.small)
                }
                .fixedSize(horizontal: false, vertical: true)
                .editorNoticeSurface()
                .accessibilityElement(children: .contain)
            }
        }
        .task(id: file) {
            metadata = .empty
            videoSummary = nil
            guard let file else { return }
            async let info = RecordingFileMetadata.load(for: file)
            let summary = await Self.videoInfo(file)
            let loaded = await info
            guard !Task.isCancelled else { return }
            metadata = loaded
            videoSummary = summary
        }
    }

    private func poster(_ url: URL) -> some View {
        ExportedMovieButton(file: url, metadata: metadata).id(url)
    }

    private func exportedHeader(_ files: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                MediaFinishCheck()
                Text(title).font(BlitzType.strong).foregroundStyle(BlitzUI.accent)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                dismissButton
            }
            if files.count > 1, let file {
                BlitzDropdown(configuration: .init(title: "Exported video", selection: Binding(
                    get: { file }, set: { selectedFile = $0 }),
                    options: files.map { .init(value: $0, title: $0.lastPathComponent, detail: nil) }))
                    .controlSize(.small)
            } else if let file {
                Text(file.deletingPathExtension().lastPathComponent)
                    .font(BlitzType.title).foregroundStyle(BlitzUI.primaryText)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help(file.path)
            }
            Text(specifications)
                .font(BlitzType.caption.monospacedDigit())
                .foregroundStyle(BlitzUI.supportingText)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dismissButton: some View {
        Button(action: configuration.dismiss) { Image(systemName: "xmark") }
            .blitzButton(.quiet).controlSize(.mini)
            .accessibilityLabel("Dismiss").help("Dismiss")
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 9 : 14) {
            if let file {
                RecordingThumbnailButton(image: metadata.thumbnail, durationLabel: metadata.durationLabel, height: compact ? 48 : 72,
                                         help: "Play \(file.lastPathComponent)\nDrag to drop the video into another app") {
                    NSWorkspace.shared.open(file)
                }
                .onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }
                .accessibilityLabel("Play exported video")
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(BlitzType.symbol(20)).foregroundStyle(BlitzUI.warning).frame(width: 40)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(BlitzType.headline).lineLimit(1).minimumScaleFactor(0.82)
                    .foregroundStyle(BlitzUI.primaryText)
                ForEach(details, id: \.self) { line in
                    Text(line)
                        .font(BlitzType.caption.monospacedDigit())
                        .foregroundStyle(BlitzUI.supportingText)
                        .lineLimit(file == nil ? 3 : 1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(line)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            dismissButton
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var specifications: String {
        [videoSummary, file?.pathExtension.uppercased(), metadata.sizeLabel].compactMap { $0 }.joined(separator: "  ·  ")
    }

    private var title: String {
        switch configuration.result {
        case .exported(let files): files.count > 1 ? "Exported \(files.count) videos" : "Video exported"
        case .exportFailed: "Export failed"
        case .shared: copyFeedback == .failed ? "Link ready" : "Link ready and copied"
        case .shareFailed: "Upload stopped"
        }
    }

    private var details: [String] {
        switch configuration.result {
        case .exported: return []
        case .exportFailed(let message), .shareFailed(let message):
            return [message]
        case .shared(let link, _):
            return [Self.linkLabel(link), "Anyone with the link can watch"]
        }
    }

    @ViewBuilder private var actions: some View {
        switch configuration.result {
        case .exported: EmptyView()
        case .shared(let link, _):
            HStack(spacing: 6) {
                Button("Copy link", systemImage: BlitzSymbols.copyLink) { copy(link) }
                    .blitzButton(.secondary)
                BlitzInlineActions(entries: [
                    .item(.init(title: "Open link", systemImage: BlitzSymbols.openLink) { NSWorkspace.shared.open(link) }),
                    .item(.init(title: "Manage sharing", systemImage: BlitzSymbols.share, action: configuration.showSharing))
                ])
            }
        case .shareFailed:
            Button("View upload", systemImage: BlitzSymbols.share, action: configuration.showSharing)
                .blitzButton(.secondary)
        case .exportFailed:
            EmptyView()
        }
    }

    private func playbackActions(_ file: URL) -> some View {
        HStack(spacing: 8) {
            Button { NSWorkspace.shared.open(file) } label: {
                Label("Play", systemImage: "play").frame(maxWidth: .infinity)
            }.blitzButton(.accent)
            Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                Label("Show in Finder", systemImage: BlitzSymbols.folder).frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .help(file.path)
        }
    }

    private func shareActions(_ file: URL) -> some View {
        HStack(spacing: 8) {
            if configuration.canShare {
                Button { configuration.share(file) } label: {
                    Label("Share link", systemImage: BlitzSymbols.share).frame(maxWidth: .infinity)
                }.blitzButton(.secondary)
            } else {
                ShareLink(item: file) {
                    Label("Share", systemImage: BlitzSymbols.share).frame(maxWidth: .infinity)
                }.blitzButton(.secondary)
            }
            Button { configuration.sendToBlitzReels(file) } label: {
                HStack(spacing: 6) {
                    BlitzReelsPitch.mark?.resizable().scaledToFit().frame(width: 17, height: 13)
                    Text("BlitzReels")
                }.frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)
            .help("Send to BlitzReels")
            .accessibilityLabel("Send to BlitzReels")
        }
    }

    private static func videoInfo(_ file: URL) async -> String? {
        let asset = AVURLAsset(url: file)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform, fps) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate),
              fps.isFinite, fps > 0 else { return nil }
        let dimensions = size.applying(transform)
        let rate = fps.formatted(.number.precision(.fractionLength(0...2)))
        return "\(Int(abs(dimensions.width).rounded())) × \(Int(abs(dimensions.height).rounded()))  ·  \(rate) fps"
    }

    private func copy(_ link: URL) {
        copyFeedback = .copying
        Task { copyFeedback = await BlitzClipboard.copy(link.absoluteString) ? .copied : .failed }
    }

    private static func linkLabel(_ link: URL) -> String {
        (link.host() ?? "") + link.path()
    }
}
