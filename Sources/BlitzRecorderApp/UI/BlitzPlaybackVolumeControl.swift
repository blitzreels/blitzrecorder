import SwiftUI

struct BlitzPlaybackVolumeControl: View {
    struct Configuration {
        let volume: Binding<Double>
        let sliderWidth: ClosedRange<CGFloat>
        let onToggleMute: () -> Void
    }

    let configuration: Configuration

    private var percentage: String {
        "\(Int((configuration.volume.wrappedValue * 100).rounded()))%"
    }

    var body: some View {
        HStack(spacing: 4) {
            BlitzPlaybackMuteButton(configuration: .init(
                volume: configuration.volume.wrappedValue, onToggleMute: configuration.onToggleMute
            ))
            BlitzSlider(configuration: .init(
                title: "Playback volume", value: configuration.volume, range: 0...1, step: 0,
                valueLabel: percentage, onEditingChanged: { _ in }
            ))
                .frame(minWidth: configuration.sliderWidth.lowerBound, idealWidth: configuration.sliderWidth.lowerBound,
                       maxWidth: configuration.sliderWidth.upperBound)
                .help("Listening volume for preview playback. Export audio is unchanged.")
            Text(percentage)
                .font(BlitzType.footnote.monospaced())
                .foregroundStyle(BlitzUI.secondaryText)
                .monospacedDigit()
                .frame(width: 32, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback volume")
    }
}

struct BlitzPlaybackMuteButton: View {
    struct Configuration {
        let volume: Double
        let onToggleMute: () -> Void
    }

    let configuration: Configuration

    private var symbolName: String {
        let volume = configuration.volume
        return volume == 0 ? "speaker.slash" : (volume < 0.5 ? "speaker.wave.1" : "speaker.wave.2")
    }

    var body: some View {
        BlitzToolbarButton(configuration: .init(
            title: configuration.volume == 0 ? "Unmute" : "Mute",
            symbolName: symbolName,
            showsTitle: false,
            action: configuration.onToggleMute
        ))
        .help(configuration.volume == 0 ? "Restore listening volume" : "Mute preview playback")
    }
}
