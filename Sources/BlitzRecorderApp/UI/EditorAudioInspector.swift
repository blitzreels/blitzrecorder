import SwiftUI

struct EditorAudioInspector<Music: View>: View {
    struct Configuration {
        let vm: RecorderViewModel
        let playback: EditorPlaybackController
        let hasMusic: Bool
        @ViewBuilder let music: () -> Music
    }

    let configuration: Configuration
    @State private var error: String?
    @State private var suggestedLevel: VoiceCleanupLevel?
    private var settings: VoiceCleanupSettings { configuration.vm.lastExportedProject?.edits.voiceCleanup ?? .disabled }
    private var microphoneURL: URL? {
        configuration.vm.lastExportedProject?.sources.first { $0.role == "microphone" && $0.exists }
            .map { URL(fileURLWithPath: $0.path) }
    }
    private var volumeSources: [CaptureSource] {
        [CaptureSource.microphone, .systemAudio].filter { configuration.playback.muteableSources.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: EditorInspectorMetrics.sectionSpacing) {
            if !volumeSources.isEmpty {
                EditorInspectorSection(configuration: .init(title: "Volume", content: {
                    ForEach(volumeSources, id: \.self) { source in
                        EditorTrackVolumeSlider(configuration: .init(
                            title: source == .microphone ? "Microphone" : "Mac audio",
                            source: source, playback: configuration.playback,
                            onCommit: configuration.vm.changeEditorTrackVolume))
                    }
                }))
            }
            if microphoneURL != nil {
                EditorInspectorSection(configuration: .init(title: "Voice cleanup", content: { cleanup }))
            }
            EditorInspectorSection(configuration: .init(title: "Music", content: {
                configuration.music()
                if configuration.hasMusic {
                    Toggle("Lower music while you talk", isOn: Binding(get: { settings.ducksMusic }, set: { value in
                        var settings = settings; settings.ducksMusic = value; save(settings)
                    }))
                    .toggleStyle(.blitzSwitch)
                    .help("Music gets quieter while you talk and comes back between sentences.")
                }
            }))
            if let error { Text(error).font(BlitzType.caption).foregroundStyle(BlitzUI.warning) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: microphoneURL) {
            suggestedLevel = nil
            guard let microphoneURL else { return }
            let level = await Task.detached(priority: .userInitiated) {
                Result { try RoomNoise.suggestedLevel(for: microphoneURL) }.noted(as: "Measuring the room noise")
            }.value
            guard !Task.isCancelled else { return }
            suggestedLevel = level
        }
    }

    private var cleanup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Clean up microphone", isOn: Binding(get: { settings.isEnabled }, set: { value in
                var updated = settings
                if value && updated == .disabled {
                    updated = (suggestedLevel ?? .medium).applied(to: updated)
                    updated.enhancesVoice = true
                }
                updated.isEnabled = value
                save(updated)
            }))
            .toggleStyle(.blitzSwitch)
            Text("Makes your voice clear and loud. Your video isn't changed.")
                .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if settings.isEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Text("Noise reduction").font(BlitzType.label)
                        Spacer(minLength: 0)
                        BlitzDropdown(configuration: .init(
                            title: "Noise reduction",
                            selection: Binding(get: { VoiceCleanupLevel(settings: settings) }, set: { level in
                                save(level.applied(to: settings))
                            }),
                            options: VoiceCleanupLevel.available.map {
                                .init(value: $0, title: $0.title, detail: $0.detail)
                            },
                            width: .content
                        ))
                    }
                    Text(suggestedLevel.map { "Suggested for this recording: \($0.title)" } ?? " ")
                        .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                }
                Toggle(isOn: Binding(get: { settings.enhancesVoice }, set: { value in
                    var settings = settings; settings.enhancesVoice = value; save(settings)
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Studio voice")
                            .font(BlitzType.label)
                        Text("A clearer, fuller voice with softer \"s\" sounds, as loud as a podcast every time.")
                            .font(BlitzType.caption)
                            .foregroundStyle(BlitzUI.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.blitzSwitch)
                cleanupStatus
                if configuration.playback.audioProgress == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        BlitzSegmentedPicker(configuration: .init(
                            title: "Compare", options: [true, false],
                            selection: Binding(get: { configuration.playback.bypassesVoiceCleanup },
                                               set: configuration.playback.setVoiceCleanupBypassed),
                            label: { $0 ? "Before" : "After" }
                        ))
                        Text("Switch while playing to hear the difference. Exports always use After.")
                            .font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
                    }
                }
                Toggle("Even out speech volume", isOn: Binding(get: { settings.normalizesSpeech }, set: { value in
                    var settings = settings; settings.normalizesSpeech = value; save(settings)
                }))
                .toggleStyle(.blitzSwitch)
            }
        }
    }

    /// Fixed height so the line can change between working and done without moving the controls below it.
    private var cleanupStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let progress = configuration.playback.audioProgress {
                Text("Cleaning your voice… \(Int((progress * 100).rounded()))%")
                    .font(BlitzType.caption.monospacedDigit()).foregroundStyle(BlitzUI.supportingText)
                ProgressView(value: progress).progressViewStyle(.linear).tint(BlitzUI.accent)
            } else if configuration.playback.heardMicrophoneURL == nil {
                Label("Getting ready…", systemImage: "hourglass")
                    .font(BlitzType.caption).foregroundStyle(BlitzUI.supportingText)
            } else {
                Label(configuration.playback.bypassesVoiceCleanup
                      ? "You're hearing the original voice"
                      : "Done · you're hearing the cleaned voice",
                      systemImage: configuration.playback.bypassesVoiceCleanup ? "waveform" : "checkmark.circle.fill")
                    .font(BlitzType.caption).foregroundStyle(BlitzUI.supportingText)
            }
        }
        .frame(height: 34, alignment: .topLeading)
        .animation(.easeOut(duration: 0.12), value: configuration.playback.audioProgress == nil)
    }

    private func save(_ settings: VoiceCleanupSettings) {
        guard var edits = configuration.vm.lastExportedProject?.edits else { return }
        configuration.playback.pauseForEditing()
        edits.voiceCleanup = settings
        if !configuration.vm.applyTimelineEdits(.init(edits: edits, actionName: "Change Voice Cleanup")) {
            error = configuration.vm.detailMessage
        }
    }
}
