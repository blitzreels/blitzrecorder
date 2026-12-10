import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorInspectorTabBar: View {
    struct Configuration {
        let selection: Binding<EditorInspectorTab>
        /// A multicam project leads with its Cameras tab.
        let showsCameras: Bool
    }

    let configuration: Configuration

    private var tabs: [EditorInspectorTab] {
        (configuration.showsCameras ? [.cameras] : []) + [.layout, .color, .silence, .mistakes, .captions, .text, .zoom, .privacy, .audio, .exports, .blitzReels]
    }

    var body: some View {
        BlitzToolTabBar(configuration: .init(
            title: "Editor tools",
            options: tabs,
            selection: configuration.selection.wrappedValue,
            label: { $0.rawValue },
            symbolName: { $0.systemImage },
            brandImage: { $0 == .blitzReels ? BlitzReelsPitch.mark : nil },
            help: {
                switch $0 {
                case .cameras: "Pick which camera is on screen and whose sound plays"
                case .layout: "Scene layout and canvas"
                case .color: "Grade each camera"
                case .mistakes: "Lines said twice, filler words and sounds without words"
                case .exports: "Save a file, share a link, and see earlier exports"
                case .blitzReels: BlitzReelsPitch.tagline
                default: $0.rawValue
                }
            },
            isOptionEnabled: { _ in true },
            select: { configuration.selection.wrappedValue = $0 }
        ))
    }
}

struct EditorBackgroundMusicControl: View {
    @Binding var backgroundMusic: ExportBackgroundMusic?
    @Binding var backgroundMusicBookmarkData: Data?
    let persist: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                BlitzIconTile(symbolName: "music.note", isSelected: backgroundMusic != nil, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(backgroundMusic?.url.lastPathComponent ?? "No music")
                        .font(BlitzType.section)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(backgroundMusic == nil ? "Add a song to play under your video" : "Loops until the video ends")
                        .font(BlitzType.captionEmphasis)
                        .foregroundStyle(BlitzUI.secondaryText)
                }
                Spacer(minLength: 0)
                Button {
                    if backgroundMusic == nil {
                        chooseBackgroundMusic()
                    } else {
                        backgroundMusic = nil
                        backgroundMusicBookmarkData = nil
                        persist("Remove Background Music")
                    }
                } label: {
                    Label(backgroundMusic == nil ? "Choose…" : "Remove",
                          systemImage: backgroundMusic == nil ? "plus" : BlitzSymbols.delete)
                }
                .blitzButton(.secondary)
                .controlSize(.small)
                .accessibilityLabel(backgroundMusic == nil ? "Choose background music" : "Remove background music")
                .help(backgroundMusic == nil ? "Choose an audio file" : "Remove background music")
            }

            if backgroundMusic != nil {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.1")
                        .font(BlitzType.glyph(10))
                        .foregroundStyle(BlitzUI.secondaryText)
                    BlitzSlider(configuration: .init(
                        title: "Music volume",
                        value: volumeBinding,
                        range: 0...1,
                        step: 0.01,
                        valueLabel: volumeLabel,
                        onEditingChanged: { isEditing in
                            if !isEditing {
                                persist("Change Music Volume")
                            }
                        }
                    ))
                    Text(volumeLabel)
                        .font(BlitzType.captionEmphasis.monospacedDigit())
                        .monospacedDigit()
                        .foregroundStyle(BlitzUI.supportingText)
                        .frame(width: 36, alignment: .trailing)
                }

                Text("Mixed during export with a smooth fade-out.")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
        }
    }

    var volumeLabel: String {
        Self.volumeLabel(for: backgroundMusic)
    }

    static func volumeLabel(for music: ExportBackgroundMusic?) -> String {
        "\(Int(((music?.volume ?? 0) * 100).rounded()))%"
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { backgroundMusic?.volume ?? 0.18 },
            set: { volume in
                guard let selection = backgroundMusic else { return }
                backgroundMusic = ExportBackgroundMusic(
                    url: selection.url,
                    volume: min(1, max(0, volume))
                )
            }
        )
    }

    private func chooseBackgroundMusic() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Use Music"
        panel.message = "Choose background music to loop under this export."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backgroundMusic = ExportBackgroundMusic(url: url, volume: 0.18)
        backgroundMusicBookmarkData = RecordingSettingsStore.bookmarkData(for: url)
        persist("Add Background Music")
    }
}
