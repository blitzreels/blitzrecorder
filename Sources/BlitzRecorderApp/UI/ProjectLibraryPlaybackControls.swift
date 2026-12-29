import SwiftUI

@MainActor
struct ProjectLibraryPlaybackControls: View {
    struct Configuration {
        let controller: EditorPlaybackController
        let waveformSamples: [Float]
        let isFullScreen: Bool
        let onToggleFullScreen: () -> Void
    }

    let configuration: Configuration

    var body: some View {
        let isPlaying = configuration.controller.isPlaying
        HStack(spacing: 10) {
            Button {
                configuration.controller.togglePlayback()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(BlitzType.glyph(12))
                    .foregroundStyle(BlitzUI.inverseText)
                    .offset(x: isPlaying ? 0 : 1.5)
                    .frame(width: 34, height: 34)
                    .background(BlitzUI.primaryText, in: .circle)
                    .shadow(color: BlitzUI.elevationShadow, radius: 6, y: 2)
            }
            .buttonStyle(BlitzPressButtonStyle())
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            .help(isPlaying ? "Pause" : "Play")

            ProjectPlaybackProgress(configuration: configuration)

            HStack(spacing: 4) {
                BlitzPlaybackRateMenu(configuration: .init(
                    rate: configuration.controller.playbackRate,
                    onRateChange: configuration.controller.setPlaybackRate
                ))
                .fixedSize()
                .padding(.trailing, 2)
                BlitzPlaybackMuteButton(configuration: .init(
                    volume: configuration.controller.playbackVolume,
                    onToggleMute: configuration.controller.togglePlaybackMute
                ))
                fullScreenButton
            }
        }
    }

    private var fullScreenButton: some View {
        BlitzToolbarButton(configuration: .init(
            title: configuration.isFullScreen ? "Exit full screen" : "Watch full screen",
            symbolName: configuration.isFullScreen ? BlitzSymbols.exitFullScreen : BlitzSymbols.fullScreen,
            showsTitle: false,
            action: configuration.onToggleFullScreen
        ))
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .help(configuration.isFullScreen ? "Exit full screen (Esc)" : "Watch full screen (⇧⌘F, or double-click the video)")
    }
}

/// Current time, waveform and length. The time is read again four times a second; the playhead moves on its own, so
/// playing does not lay out the window on every frame.
private struct ProjectPlaybackProgress: View {
    let configuration: ProjectLibraryPlaybackControls.Configuration
    @State private var reading = 0

    private var controller: EditorPlaybackController { configuration.controller }

    private var duration: Double {
        controller.outputDuration > 0 ? controller.outputDuration : controller.duration
    }

    var body: some View {
        let _ = reading
        let time = controller.displayOutputTime()
        HStack(spacing: 10) {
            timecode(time)
                .foregroundStyle(BlitzUI.primaryText)
            waveform(at: time)
                .frame(height: 30)
            timecode(duration)
                .foregroundStyle(BlitzUI.secondaryText)
        }
        .task(id: controller.isPlaying) {
            while controller.isPlaying, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                reading &+= 1
            }
        }
    }

    private func waveform(at time: Double) -> ProjectPlaybackWaveform {
        let controller = controller
        let clock: () -> Double = { controller.displayOutputTime() }
        return ProjectPlaybackWaveform(
            samples: configuration.waveformSamples,
            currentTime: time,
            liveTime: controller.isPlaying ? clock : nil,
            duration: duration,
            onScrub: { controller.scrubToOutput($0) },
            onScrubEnd: controller.endScrub
        )
    }

    private func timecode(_ time: Double) -> some View {
        BlitzTimecode(configuration: .init(time: time, duration: duration))
            .font(BlitzType.caption.monospaced())
            .monospacedDigit()
            .fixedSize()
    }
}

struct ProjectPlaybackWaveform: View {
    @State private var hoverX: CGFloat?
    @State private var isDragging = false

    private struct SeekRequest {
        let x: CGFloat
        let width: CGFloat
    }

    let samples: [Float]
    let currentTime: Double
    /// The moving time while playing; nil while paused.
    let liveTime: (() -> Double)?
    let duration: Double
    let onScrub: (Double) -> Void
    let onScrubEnd: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                PlaybackWaveformLayers(configuration: .init(
                    samples: samples, time: currentTime, liveTime: liveTime, duration: duration,
                    isActive: hoverX != nil || isDragging, accent: BlitzThemeStore.shared.accent.nsAccent
                ))
                if let hoverX, !isDragging {
                    Rectangle()
                        .fill(BlitzUI.secondaryText)
                        .frame(width: 1)
                        .offset(x: hoverX - 0.5)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverX = min(max(0, location.x), proxy.size.width)
                case .ended:
                    hoverX = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let hoverX, duration > 0 {
                    Text(timeLabel(time(.init(x: hoverX, width: proxy.size.width))))
                        .font(BlitzType.footnote.monospacedDigit())
                        .foregroundStyle(BlitzUI.primaryText)
                        .frame(width: 52, height: 20)
                        .background(BlitzUI.panelBackground, in: .rect(cornerRadius: 6, style: .continuous))
                        .offset(x: min(max(0, hoverX - 26), max(0, proxy.size.width - 52)), y: -26)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .blitzCursor(.resizeLeftRight)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        onScrub(time(.init(
                            x: value.location.x,
                            width: proxy.size.width
                        )))
                    }
                    .onEnded { _ in
                        isDragging = false
                        onScrubEnd()
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel(samples.isEmpty ? "Playback position" : "Playback waveform")
        .accessibilityValue(timeLabel(currentTime))
        .accessibilityAdjustableAction { direction in
            let step = max(1, duration / 100)
            switch direction {
            case .increment:
                onScrub(min(duration, currentTime + step))
                onScrubEnd()
            case .decrement:
                onScrub(max(0, currentTime - step))
                onScrubEnd()
            @unknown default:
                break
            }
        }
        .help("Click or drag to seek")
    }

    private func time(_ request: SeekRequest) -> Double {
        guard request.width > 0, duration > 0 else { return 0 }
        return min(1, max(0, request.x / request.width)) * duration
    }

    private func timeLabel(_ time: TimeInterval) -> String {
        MediaTimecode.label(.init(time: time, duration: duration))
    }
}
