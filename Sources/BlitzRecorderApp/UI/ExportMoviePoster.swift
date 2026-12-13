import AppKit
import AVFoundation
import SwiftUI

struct ExportMoviePoster: View {
    let image: Image?
    let duration: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous)
        shape.fill(BlitzUI.canvasBackground)
            .overlay {
                if let image {
                    image.resizable().scaledToFill().blur(radius: 12).opacity(0.38)
                    image.resizable().scaledToFit()
                } else {
                    Image(systemName: "film").font(BlitzType.largeTitle).foregroundStyle(BlitzUI.secondaryText)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Text(duration).font(BlitzType.footnote.monospacedDigit())
                        .foregroundStyle(BlitzUI.onMediaText)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(BlitzUI.canvasBackground.opacity(0.88), in: .capsule)
                        .padding(6)
                }
            }
            .clipShape(shape)
            .overlay { BlitzEdgeHighlight(cornerRadius: BlitzUI.cardRadius) }
            .shadow(color: BlitzUI.deepShadow, radius: 5, y: 3)
            .background {
                shape.fill(BlitzUI.accent.opacity(0.16))
                    .overlay { shape.strokeBorder(BlitzUI.accent.opacity(0.32)) }
                    .rotationEffect(.degrees(appeared || reduceMotion ? -4 : 0))
                    .offset(y: -2)
            }
            .onAppear {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.48, bounce: 0.22)) { appeared = true }
            }
    }
}

struct ExportSkimPosition: Equatable {
    let fraction: Double

    init(_ value: Double) {
        fraction = value.isFinite ? min(1, max(0, value)) : 0
    }

    func seconds(in duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        return min(fraction * duration, max(0, duration - 1 / 30))
    }
}

@Observable @MainActor
final class ExportSkimmer {
    private(set) var position: ExportSkimPosition?
    private(set) var preview: CGImage?
    private(set) var timeLabel: String?
    @ObservationIgnored private var requests: AsyncStream<ExportSkimPosition>.Continuation?

    func move(_ target: ExportSkimPosition?) {
        guard target != position else { return }
        position = target
        if let target {
            requests?.yield(target)
        } else {
            preview = nil
            timeLabel = nil
        }
    }

    func read(_ file: URL) async {
        let (stream, continuation) = AsyncStream.makeStream(of: ExportSkimPosition.self, bufferingPolicy: .bufferingNewest(1))
        requests = continuation
        defer { continuation.finish() }
        if let position { continuation.yield(position) }
        let asset = AVURLAsset(url: file)
        guard let seconds = try? await asset.load(.duration).seconds, !Task.isCancelled,
              seconds.isFinite, seconds > 0 else { return }
        let reader = AVAssetImageGenerator(asset: asset)
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = .init(width: 440, height: 300)
        reader.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        reader.requestedTimeToleranceAfter = reader.requestedTimeToleranceBefore
        defer { reader.cancelAllCGImageGeneration() }
        for await target in stream {
            guard position != nil, !Task.isCancelled else { continue }
            let time = CMTime(seconds: target.seconds(in: seconds), preferredTimescale: 600)
            guard let frame = try? await reader.image(at: time), !Task.isCancelled, position != nil else { continue }
            preview = frame.image
            timeLabel = ClockDuration.label(frame.actualTime.seconds)
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

struct ExportedMovieButton: View {
    let file: URL
    let metadata: RecordingFileMetadata
    @State private var skimmer = ExportSkimmer()

    var body: some View {
        GeometryReader { proxy in
            Button { NSWorkspace.shared.open(file) } label: {
                ExportMoviePoster(
                    image: skimmer.preview.map { Image(decorative: $0, scale: 1) } ?? metadata.thumbnail.map(Image.init(nsImage:)),
                    duration: skimmer.timeLabel ?? metadata.durationLabel
                )
                .overlay(alignment: .bottomLeading) {
                    if let position = skimmer.position {
                        Capsule().fill(BlitzUI.accent)
                            .frame(width: max(2, (proxy.size.width - 18) * position.fraction), height: 3)
                            .padding(.horizontal, 9).padding(.bottom, 3)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    skimmer.move(ExportSkimPosition(point.x / max(1, proxy.size.width)))
                case .ended:
                    skimmer.move(nil)
                }
            }
            .onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }
            .accessibilityLabel("Play exported video")
            .help("Move across to preview · Click to play · Drag to another app")
        }
        .task(id: file) { await skimmer.read(file) }
        .onDisappear { skimmer.move(nil) }
    }
}
