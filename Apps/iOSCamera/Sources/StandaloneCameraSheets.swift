import AVFoundation
import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI

struct StandaloneTeleprompterEditorSheet: View {
    @Bindable var store: CameraCompanionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Show teleprompter on camera", isOn: $store.teleprompter.isEnabled)
                            .toggleStyle(.blitzSwitch)
                        Toggle("Auto-scroll when recording starts", isOn: $store.teleprompter.autoScrollOnRecord)
                            .toggleStyle(.blitzSwitch)
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            BlitzUI.sectionLabel("Script")
                            Spacer()
                            if store.teleprompter.trimmedText.isEmpty {
                                Button("Load Sample") {
                                    store.teleprompter.scriptText = StandaloneTeleprompterSettings.sampleScript
                                    store.teleprompter.isEnabled = true
                                }
                                .blitzButton(.quiet)
                                .controlSize(.small)
                            } else {
                                Button("Clear") {
                                    store.teleprompter.scriptText = ""
                                }
                                .blitzButton(.quiet)
                                .controlSize(.small)
                            }
                        }
                        TextEditor(text: $store.teleprompter.scriptText)
                            .font(BlitzType.callout)
                            .foregroundStyle(BlitzUI.primaryText)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 160)
                            .padding(12)
                            .background(
                                BlitzUI.controlFill,
                                in: RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous)
                            )
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                    VStack(alignment: .leading, spacing: 14) {
                        BlitzUI.sectionLabel("Text Size")
                        HStack(spacing: 8) {
                            ForEach([RemoteCameraTeleprompterSize.compact, .regular, .large], id: \.self) { size in
                                Button {
                                    store.teleprompter.size = size
                                } label: {
                                    Text(Self.sizeLabel(size))
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.teleprompter.size == size ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }

                        BlitzUI.sectionLabel("Scroll Speed")
                        HStack(spacing: 8) {
                            ForEach(StandaloneTeleprompterSpeed.allCases) { speed in
                                Button {
                                    store.teleprompter.speed = speed
                                } label: {
                                    Text(speed.displayName)
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.teleprompter.speed == speed ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
                }
                .padding(16)
            }
            .background(BlitzUI.panelBackground)
            .navigationTitle("Teleprompter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        if !store.teleprompter.trimmedText.isEmpty && !store.teleprompter.isEnabled {
                            store.teleprompter.isEnabled = true
                        }
                        dismiss()
                    }
                }
            }
        }
    }

    private static func sizeLabel(_ size: RemoteCameraTeleprompterSize) -> String {
        switch size {
        case .compact: return "Compact"
        case .regular: return "Regular"
        case .large: return "Large"
        }
    }
}

struct StandaloneCameraControlsSheet: View {
    @Bindable var store: CameraCompanionStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        BlitzUI.sectionLabel("Lens")
                        HStack(spacing: 8) {
                            ForEach(store.availableLenses, id: \.self) { lens in
                                Button {
                                    store.selectStandaloneLens(lens)
                                } label: {
                                    Text(Self.shortLensTitle(lens))
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.activeSettings.lens == lens ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                    VStack(alignment: .leading, spacing: 12) {
                        BlitzUI.sectionLabel("Resolution")
                        HStack(spacing: 8) {
                            ForEach(StandaloneResolutionPreset.allCases) { preset in
                                Button {
                                    store.selectStandaloneResolution(preset)
                                } label: {
                                    Text(preset.displayName)
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.activeResolutionPreset == preset ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }

                        BlitzUI.sectionLabel("Frame Rate")
                        HStack(spacing: 8) {
                            ForEach(store.supportedStandaloneFrameRates, id: \.self) { fps in
                                Button {
                                    store.selectStandaloneFrameRate(fps)
                                } label: {
                                    Text("\(fps) fps")
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.activeSettings.frameRate == fps ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                    VStack(alignment: .leading, spacing: 12) {
                        BlitzUI.sectionLabel("Framing Guide")
                        HStack(spacing: 8) {
                            ForEach(StandaloneFramingGuide.allCases) { guide in
                                Button {
                                    store.framingGuide = guide
                                } label: {
                                    Text(guide.displayName)
                                        .frame(maxWidth: .infinity)
                                }
                                .blitzButton(store.framingGuide == guide ? .accent : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                    VStack(alignment: .leading, spacing: 12) {
                        BlitzUI.sectionLabel("Capture Options")
                        if store.supportedStandaloneProfiles.count > 1 {
                            HStack(spacing: 8) {
                                ForEach(store.supportedStandaloneProfiles, id: \.self) { profile in
                                    Button {
                                        store.selectStandaloneCaptureProfile(profile)
                                    } label: {
                                        Text(profile.displayName)
                                            .frame(maxWidth: .infinity)
                                    }
                                    .blitzButton(store.activeSettings.captureProfileID == profile ? .accent : .secondary)
                                    .controlSize(.small)
                                }
                            }
                        }
                        if store.supportsAppleLogOnCurrentLens {
                            Toggle(
                                "Apple Log Color",
                                isOn: Binding(
                                    get: { store.activeSettings.colorMode != .standard },
                                    set: { _ in store.toggleStandaloneAppleLog() }
                                )
                            )
                            .toggleStyle(.blitzSwitch)
                        }
                        if store.supportsTorchOnCurrentLens {
                            Toggle(
                                "Camera Light",
                                isOn: Binding(
                                    get: { store.activeSettings.torchEnabled },
                                    set: { _ in store.toggleStandaloneTorch() }
                                )
                            )
                            .toggleStyle(.blitzSwitch)
                        }
                        HStack {
                            Text("Free space")
                                .font(BlitzType.body)
                                .foregroundStyle(BlitzUI.secondaryText)
                            Spacer()
                            Text(store.freeStorageLabel)
                                .font(BlitzType.numeric)
                                .foregroundStyle(BlitzUI.primaryText)
                        }
                    }
                    .padding(16)
                    .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
                }
                .padding(16)
            }
            .background(BlitzUI.panelBackground)
            .navigationTitle("Camera Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    static func shortLensTitle(_ lens: RemoteCameraLens) -> String {
        switch lens {
        case .ultraWide: return "0.5x"
        case .wide: return "1x"
        case .telephoto: return "Tele"
        case .frontWide: return "Front"
        }
    }
}

struct CameraClipTrimSheet: View {
    struct Configuration {
        let recording: CameraPendingRecording
        let durationSeconds: Double
        let onFinished: (String) -> Void
    }

    let configuration: Configuration
    @Environment(\.dismiss) private var dismiss
    @State private var startSeconds: Double = 0
    @State private var endSeconds: Double
    @State private var isTrimming = false
    @State private var errorMessage: String?

    init(configuration: Configuration) {
        self.configuration = configuration
        _endSeconds = State(initialValue: max(0.5, configuration.durationSeconds))
    }

    private var maxDuration: Double {
        max(0.5, configuration.durationSeconds)
    }

    private var trimmedLength: Double {
        max(0.2, endSeconds - startSeconds)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Selected Range")
                            .font(BlitzType.section)
                            .foregroundStyle(BlitzUI.primaryText)
                        Spacer()
                        Text("\(Self.timeText(startSeconds)) – \(Self.timeText(endSeconds)) (\(Self.timeText(trimmedLength)))")
                            .font(BlitzType.numeric)
                            .foregroundStyle(BlitzUI.accent)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        BlitzUI.sectionLabel("Start")
                        Slider(
                            value: Binding(
                                get: { startSeconds },
                                set: { next in
                                    startSeconds = min(max(0, next), max(0, endSeconds - 0.3))
                                }
                            ),
                            in: 0...max(0.3, maxDuration - 0.2)
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        BlitzUI.sectionLabel("End")
                        Slider(
                            value: Binding(
                                get: { endSeconds },
                                set: { next in
                                    endSeconds = max(min(maxDuration, next), min(maxDuration, startSeconds + 0.3))
                                }
                            ),
                            in: 0.3...maxDuration
                        )
                    }
                }
                .padding(16)
                .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.warning)
                }

                VStack(spacing: 10) {
                    Button {
                        Task { await runTrim(saveAsCopy: true) }
                    } label: {
                        Label("Save Trimmed Copy", systemImage: BlitzSymbols.edit)
                            .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.accent)
                    .controlSize(.large)
                    .disabled(isTrimming)

                    Button {
                        Task { await runTrim(saveAsCopy: false) }
                    } label: {
                        Text("Replace Original Clip")
                            .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.secondary)
                    .controlSize(.large)
                    .disabled(isTrimming)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(BlitzUI.panelBackground)
            .navigationTitle("Trim Clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .disabled(isTrimming)
                }
            }
        }
    }

    private func runTrim(saveAsCopy: Bool) async {
        isTrimming = true
        errorMessage = nil
        defer { isTrimming = false }
        do {
            let destinationURL: URL?
            if saveAsCopy {
                let library = CameraRecordingLibrary()
                destinationURL = try library.recordingURL(takeID: UUID())
            } else {
                destinationURL = nil
            }
            _ = try await CameraClipTrimmer.trim(.init(
                url: configuration.recording.url,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                destinationURL: destinationURL
            ))
            configuration.onFinished(saveAsCopy ? "Saved trimmed copy to Clips" : "Clip trimmed")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
