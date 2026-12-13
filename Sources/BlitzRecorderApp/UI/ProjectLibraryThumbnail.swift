import SwiftUI
import AVFoundation

struct ProjectLibraryThumbnail: View {
    struct Configuration {
        let metadata: ProjectLibraryMetadata
        let width: CGFloat
        let height: CGFloat
        let cornerRadius: CGFloat
        let showsDuration: Bool
    }

    let configuration: Configuration

    var allowsHover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(BlitzPreviewPreferences.animatePreviewsKey) private var animate = true
    @State private var hovered = false
    @State private var player: AVPlayer?
    @State private var ready = false

    private var hoverURL: URL? {
        hovered && allowsHover && animate && !reduceMotion ? configuration.metadata.hoverURL : nil
    }

    var body: some View {
    ZStack(alignment: .bottomTrailing) {
        BlitzUI.controlFill
        if let thumbnail = configuration.metadata.thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: configuration.width, height: configuration.height)
                .blur(radius: 8)
                .brightness(-0.12)
                .accessibilityHidden(true)
            if configuration.metadata.protectedPoster {
                Image(systemName: "lock.shield.fill")
                    .font(BlitzType.glyph(18))
                    .foregroundStyle(BlitzUI.onMediaText)
                    .padding(6)
                    .background(.black.opacity(0.5), in: Circle())
                    .frame(width: configuration.width, height: configuration.height)
                    .accessibilityLabel("Protected preview")
                    .help("Open the recording to preview privacy effects")
            } else {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(width: configuration.width, height: configuration.height)
            }
        } else {
            ZStack {
                LinearGradient(
                    colors: [
                        BlitzUI.hoverFill,
                        BlitzUI.cardFill
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: configuration.metadata.sourceRoles.isDisjoint(with: ["screen", "camera"])
                    && !configuration.metadata.sourceRoles.isDisjoint(with: ["microphone", "systemAudio"])
                    ? "waveform" : "film")
                    .font(BlitzType.glyph(20))
                    .foregroundStyle(BlitzUI.secondaryText)
            }
        }

        if let player, hoverURL != nil {
            ProjectLibraryExportedPlayer(configuration: .init(player: player, onReadyForDisplay: { ready = $0 }))
                .frame(width: configuration.width, height: configuration.height)
                .opacity(ready ? 1 : 0)
                .allowsHitTesting(false)
        }

        if configuration.showsDuration,
           let duration = configuration.metadata.durationSeconds {
            BlitzTimecode(configuration: .init(time: duration, duration: duration))
                .font(BlitzType.footnote.monospaced())
                .foregroundStyle(BlitzUI.onMediaText)
                .padding(.horizontal, 4)
                .frame(height: 18)
                .background(.black.opacity(0.8), in: .rect(cornerRadius: 4))
                .padding(4)
        }
    }
    .frame(width: configuration.width, height: configuration.height)
    .onHover { hovered = $0 }
    .task(id: hoverURL) {
        player?.pause()
        player = nil
        ready = false
        guard let hoverURL else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        let preview = AVPlayer(url: hoverURL)
        preview.isMuted = true
        preview.volume = 0
        let start = configuration.metadata.hoverStart
        preview.currentItem?.forwardPlaybackEndTime = CMTime(seconds: start + 5, preferredTimescale: 600)
        if start > 0 { await preview.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
        guard !Task.isCancelled else { return }
        player = preview
        preview.play()
    }
    .onDisappear {
        hovered = false
        player?.pause()
        player = nil
    }
    .clipShape(.rect(cornerRadius: configuration.cornerRadius))
    .overlay {
        RoundedRectangle(
            cornerRadius: configuration.cornerRadius,
            style: .continuous
        )
        .strokeBorder(BlitzUI.separator, lineWidth: 1)
    }
    }
}
