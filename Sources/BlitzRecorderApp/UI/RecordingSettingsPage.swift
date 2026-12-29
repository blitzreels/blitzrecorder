import AppKit
import SwiftUI

struct RecordingSettingsPage: View {
    @Bindable var vm: RecorderViewModel
    let pane: SettingsPane
    @Binding var target: RecordingSection?
    @State private var advanced = false
    @State private var hoverCursor = false
    @State private var draftPrivacy: ChromePrivacy.Options?
    @AppStorage(BlitzPreviewPreferences.animatePreviewsKey) private var animatePreviews = true
    @AppStorage(AfterRecordingPreference.key) private var afterRecording = AfterRecordingDestination.editor
    @Bindable private var recordingControls = RecordingControls.shared

    private var canEdit: Bool {
        vm.state == .idle && vm.session.countdownTask == nil
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    SettingsPageHeader(.init(title: pane.title, detail: pane.subtitle, status: nil))
                    if pane == .transcription {
                        RecordingTranscriptionSettingsSection(vm: vm).id(RecordingSection.transcript)
                    } else if pane == .files {
                        recordingSummary
                        qualitySection.id(RecordingSection.quality)
                        storageSection.id(RecordingSection.storage)
                    } else {
                        recordingSummary
                        livePreviewSection.id(RecordingSection.before)
                        effectsSection.id(RecordingSection.effects)
                        duringRecordingSection.id(RecordingSection.during)
                        afterRecordingSection.id(RecordingSection.after)
                    }
                }
                .settingsPageContent()
            }
            .task(id: target) {
                guard let section = target, section.pane == pane else { return }
                if section == .advanced { advanced = true }
                await Task.yield()
                guard !Task.isCancelled else { return }
                reader.scrollTo(section, anchor: .top)
                target = nil
            }
        }
        .background(BlitzUI.projectLibraryBackground)
        .foregroundStyle(BlitzUI.primaryText)
    }

    private var livePreviewSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(
                    get: { vm.settings.includesRecorderUI },
                    set: { vm.setRecorderUIIncluded($0) }
                )) {
                    SettingsRowLabel(.init(
                        title: "Record BlitzRecorder UI",
                        detail: "Include the app in its own recordings. Screenshots and other apps can always capture it."
                    ))
                }
                .toggleStyle(.blitzSwitch)
                SettingReset(title: "Record BlitzRecorder UI", modified: vm.settings.includesRecorderUI) {
                    vm.setRecorderUIIncluded(false)
                }
            }
            .settingsRow()
            .disabled(!canEdit)

            SettingsRowDivider()

            HStack(spacing: 6) {
                Toggle(
                    isOn: Binding(
                        get: { vm.isLivePreviewEnabled },
                        set: { vm.setLivePreviewEnabled($0) }
                    )
                ) {
                    SettingsRowLabel(.init(
                        title: "Live preview",
                        detail: "Show the local preview. Hiding it keeps recording and virtual camera output running."
                    ))
                }
                .toggleStyle(.blitzSwitch)
                SettingReset(title: "Live preview", modified: !vm.isLivePreviewEnabled) {
                    vm.setLivePreviewEnabled(true)
                }
            }
            .settingsRow()

            SettingsRowDivider()

            BlitzAdaptiveRow() {
                SettingsRowLabel(.init(
                    title: "Countdown",
                    detail: "Press Esc to cancel the countdown."
                ))
                SettingReset(title: "Countdown", modified: vm.session.countdownSeconds != RecordingCountdownPreference.defaultSeconds) { vm.setCountdownSeconds(RecordingCountdownPreference.defaultSeconds) }
                BlitzSegmentedPicker(configuration: .init(
                    title: "Countdown",
                    options: RecordingCountdownPreference.options,
                    selection: Binding(get: { vm.session.countdownSeconds }, set: { vm.setCountdownSeconds($0) }),
                    label: { $0 == 0 ? "Off" : "\($0) s" }
                ))
                .frame(width: 180)
            }
            .settingsRow()
            .disabled(!canEdit)
        }
        .settingsSection(.init(
            title: "Before recording",
            detail: nil,
            systemImage: "eye"
        ))
    }

    private var duringRecordingSection: some View {
        BlitzAdaptiveRow() {
            SettingsRowLabel(.init(
                title: "Recording controls",
                detail: "\(recordingControls.mode.help) Press \(RecordingControls.shortcutLabel) in any app to hide or show them, or right-click them to switch."
            ))
            SettingReset(title: "Recording controls", modified: recordingControls.mode != RecordingControls.defaultMode) {
                recordingControls.mode = RecordingControls.defaultMode
            }
            BlitzSegmentedPicker(configuration: .init(
                title: "Recording controls",
                options: RecordingControlsMode.allCases,
                selection: $recordingControls.mode,
                label: \.title,
                help: \.help
            ))
            .frame(width: 240)
        }
        .settingsRow()
        .settingsSection(.init(
            title: "During recording",
            detail: nil,
            systemImage: "record.circle"
        ))
    }

    private var afterRecordingSection: some View {
        BlitzAdaptiveRow() {
            SettingsRowLabel(.init(
                title: "Open the new recording in",
                detail: afterRecording.help
            ))
            SettingReset(title: "After recording", modified: afterRecording != .editor) { afterRecording = .editor }
            BlitzSegmentedPicker(configuration: .init(
                title: "Open the new recording in",
                options: AfterRecordingDestination.allCases,
                selection: $afterRecording,
                label: \.title,
                help: \.help
            ))
            .frame(width: 180)
        }
        .settingsRow()
        .settingsSection(.init(
            title: "After recording",
            detail: nil,
            systemImage: "stop.circle"
        ))
    }

    private var recordingSummary: some View {
        let settings = vm.settings
        let sources = CaptureSource.allCases.filter { settings.enabledSources.contains($0) }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text(canEdit ? "Your next recording" : "Current recording")
                        .font(BlitzType.headline)
                    Spacer(minLength: 0)
                    if pane == .recording {
                        Button("Files & Quality", systemImage: "slider.horizontal.3") {
                            vm.showSettings(.files)
                        }
                        .blitzButton(.secondary)
                        .controlSize(.small)
                        .help("Resolution, frame rate, encoding and storage")
                    }
                }
                HStack(spacing: 0) {
                    recordingMetric(("Resolution", settings.outputResolution.displayName))
                    metricDivider
                    recordingMetric(("Frame rate", "\(settings.framesPerSecond) fps"))
                    metricDivider
                    recordingMetric(("Format", settings.outputVideoFormat.rawValue.uppercased()))
                    metricDivider
                    recordingMetric(("Aspect ratio", settings.layout.shortLabel))
                        .help(settings.layout.rawValue)
                }
                if sources.isEmpty {
                    Label("No sources selected", systemImage: "exclamationmark.circle")
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.warning)
                } else {
                    sourceDetails(sources)
                }
                if !canEdit {
                    Label("Capture settings are locked until this recording ends.", systemImage: "lock")
                        .font(BlitzType.body)
                        .foregroundStyle(BlitzUI.supportingText)
                }
            }
            .padding(.vertical, 16)

            if pane == .recording {
                SettingsRowDivider()
                RecordingProfiles(vm: vm, compact: false).id(RecordingSection.profiles)
            }
        }
        .settingsCard()
        .overlay {
            RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous)
                .strokeBorder(BlitzUI.separator)
                .allowsHitTesting(false)
        }
    }

    private var metricDivider: some View {
        Rectangle().fill(BlitzUI.panelStroke).frame(width: 1, height: 32).padding(.trailing, 16)
    }

    private func recordingMetric(_ metric: (label: String, value: String)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(metric.label).font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText)
            Text(metric.value).font(BlitzType.title.monospacedDigit()).foregroundStyle(BlitzUI.primaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func sourceDetails(_ sources: [CaptureSource]) -> some View {
        let tracks = HStack(spacing: 14) {
            ForEach(sources, id: \.self) { source in
                Label(source.shortLabel, systemImage: source.symbolName)
                    .help(source.rawValue)
            }
        }
        .font(BlitzType.label)
        .foregroundStyle(BlitzUI.supportingText)
        let estimate = RecordingStorageEstimate(settings: vm.settings)
        let size = Label("≈ \(estimate.sourceSize) / min", systemImage: "internaldrive")
            .font(BlitzType.caption.monospacedDigit())
            .foregroundStyle(BlitzUI.secondaryText)
            .help("Estimated source file size per minute. Actual size depends on camera resolution and content.")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { tracks.fixedSize(); Spacer(minLength: 8); size.fixedSize() }
            VStack(alignment: .leading, spacing: 8) { tracks; size }
        }
    }

    private var effectsSection: some View {
        let privacy = draftPrivacy ?? vm.settings.chromePrivacy
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                EditorMotionPreview(configuration: .init(
                    effect: .smoothing(vm.settings.includeCursor),
                    source: .init(screen: nil, camera: nil, background: vm.settings.canvasBackgroundStyle, offSources: []),
                    cursorStyle: .standard, isAnimating: hoverCursor && animatePreviews
                ))
                .frame(width: 100, height: 58)
                .background(BlitzUI.controlFill, in: .rect(cornerRadius: BlitzUI.controlRadius))
                .opacity(vm.settings.includeCursor ? 1 : 0.3)
                .onHover { hoverCursor = $0 }
                Toggle(isOn: Binding(get: { vm.settings.includeCursor }, set: vm.setCursorIncluded)) {
                    SettingsRowLabel(.init(title: "Include cursor", detail: "Capture pointer movement for the editor."))
                }
                .toggleStyle(.blitzSwitch)
                SettingReset(title: "Include cursor", modified: !vm.settings.includeCursor) { vm.setCursorIncluded(true) }
            }
            .settingsRow()
            SettingsRowDivider()
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 5) {
                    VStack(spacing: 4) {
                        HStack(spacing: 3) {
                            ForEach(0..<3, id: \.self) { _ in Capsule().fill(BlitzUI.secondaryText).frame(height: 4) }
                        }
                        Capsule().fill(BlitzUI.secondaryText).frame(height: 6)
                        if privacy.bookmarks { Capsule().fill(BlitzUI.secondaryText).frame(height: 3) }
                    }
                    .blur(radius: privacy.enabled ? 3 : 0)
                    .frame(height: 16 * privacy.scale)
                    .clipped()
                    RoundedRectangle(cornerRadius: 4).fill(BlitzUI.accent.opacity(0.35))
                }
                .padding(7)
                .frame(width: 100, height: 58)
                .background(BlitzUI.controlFill, in: .rect(cornerRadius: BlitzUI.controlRadius))
                .accessibilityHidden(true)
                ChromePrivacyControls(options: Binding(get: { vm.settings.chromePrivacy }, set: {
                    draftPrivacy = nil
                    vm.setChromePrivacy($0)
                }), detail: "Applies to a Chrome window. The original source file stays unblurred.",
                   preview: { draftPrivacy = $0 == vm.settings.chromePrivacy ? nil : $0 })
                SettingReset(title: "Chrome blur", modified: vm.settings.chromePrivacy != .init()) {
                    draftPrivacy = nil
                    vm.setChromePrivacy(.init())
                }
            }
            .settingsRow()
        }
        .disabled(!canEdit)
        .settingsSection(.init(title: "Cursor & privacy", detail: nil, systemImage: "cursorarrow"))
    }

    private var storageSection: some View {
        VStack(spacing: 0) {
            RecordingStorageDestinations(vm: vm, canEdit: canEdit)

            SettingsRowDivider()

            VStack(alignment: .leading, spacing: 14) {
                SettingsRowLabel(.init(
                    title: "Folders in your library",
                    detail: "Recordings in these folders show up in your library. Removing one keeps its files."
                ))
                ProjectLibraryLocationsSettings(vm: vm, canEdit: canEdit)
            }
            .settingsRow()

            SettingsRowDivider()

            SettingsRowLabel(.init(
                title: "Source tracks are kept for editing",
                detail: "Each recording keeps its original tracks in your library. Exported videos are saved separately."
            ))
            .settingsRow()

            SettingsRowDivider()

            RecordingStorageUseRows(vm: vm, canEdit: canEdit)
        }
        .settingsSection(.init(
            title: "Files",
            detail: nil,
            systemImage: "internaldrive"
        ))
    }

    private var qualitySection: some View {
        VStack(spacing: 0) {
            BlitzAdaptiveRow() {
                Text("Resolution").font(BlitzType.label)
                HStack {
                    SettingReset(title: "Resolution", modified: vm.settings.outputResolution != .p1080) { vm.setResolution(.p1080) }
                    BlitzSegmentedPicker(configuration: .init(title: "Resolution", options: OutputResolution.allCases,
                        selection: Binding(get: { vm.settings.outputResolution }, set: vm.setResolution), label: \.displayName))
                        .frame(width: 242)
                }
            }
            .settingsRow()
            SettingsRowDivider()
            BlitzAdaptiveRow() {
                Text("Frame rate").font(BlitzType.label)
                HStack {
                    SettingReset(title: "Frame rate", modified: vm.settings.framesPerSecond != 30) { vm.setFrameRate(30) }
                    BlitzSegmentedPicker(configuration: .init(title: "Frame rate", options: RecordingSettings.supportedFrameRates,
                        selection: Binding(get: { vm.settings.framesPerSecond }, set: vm.setFrameRate), label: { "\($0) fps" }))
                        .frame(width: 210)
                }
            }
            .settingsRow()
            SettingsRowDivider()
            BlitzAdaptiveRow() {
                Text("Video format").font(BlitzType.label)
                HStack {
                    SettingReset(title: "Video format", modified: vm.settings.outputVideoFormat != .mov) { vm.setFormat(.mov) }
                    BlitzSegmentedPicker(configuration: .init(title: "Video format", options: OutputVideoFormat.allCases,
                        selection: Binding(get: { vm.settings.outputVideoFormat }, set: vm.setFormat),
                        label: { $0.rawValue.uppercased() }))
                        .frame(width: 180)
                }
            }
            .settingsRow()
            SettingsRowDivider()
            BlitzAdaptiveRow() {
                SettingsRowLabel(.init(
                    title: "Audio quality",
                    detail: vm.settings.audioQuality.plainDescription
                ))

                SettingReset(title: "Audio quality", modified: vm.settings.audioQuality != .standard) { vm.setAudioQuality(.standard) }
                BlitzDropdown(configuration: .init(
                    title: "Audio quality",
                    selection: audioQualityBinding,
                    options: AudioQuality.allCases.map {
                        .init(value: $0, title: $0.displayName, detail: $0.plainDescription)
                    }
                ))
                .frame(width: 180)
                .disabled(!canEdit)
            }
            .settingsRow()

            SettingsRowDivider()
            BlitzInspectorDisclosure(configuration: .init(title: "Advanced", detail: qualityPresentation.finalBitrateLabel,
                isExpanded: $advanced) {
                advancedControls
            })
            .settingsRow()
            .id(RecordingSection.advanced)
        }
        .disabled(!canEdit)
        .settingsSection(.init(title: "Quality", detail: nil, systemImage: "dial.medium"))
    }

    private var advancedControls: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                BlitzAdaptiveRow() {
                    SettingsRowLabel(.init(
                        title: "Video bitrate",
                        detail: vm.settings.customVideoBitrate == nil
                            ? "Automatic · \(qualityPresentation.finalBitrateLabel) for your resolution and frame rate."
                            : "Custom · Higher keeps more detail and makes bigger files."
                    ))
                    SettingReset(title: "Video bitrate", modified: vm.settings.customVideoBitrate != nil) { vm.setCustomVideoBitrate(nil) }
                    BlitzSegmentedPicker(configuration: .init(
                        title: "Video bitrate",
                        options: [false, true],
                        selection: Binding(
                            get: { vm.settings.customVideoBitrate != nil },
                            set: { custom in
                                vm.setCustomVideoBitrate(custom ? vm.settings.autoVideoBitrate : nil)
                            }
                        ),
                        label: { $0 ? "Custom" : "Automatic" }
                    ))
                    .controlSize(.small)
                    .fixedSize()
                }
                if vm.settings.customVideoBitrate != nil {
                    HStack(spacing: 12) {
                        BlitzSlider(configuration: .init(
                            title: "Video bitrate",
                            value: bitrateBinding,
                            range: Double(RecordingSettings.minCustomVideoBitrate / 1_000_000)
                                ... Double(RecordingSettings.maxCustomVideoBitrate / 1_000_000),
                            step: 1,
                            valueLabel: "\(Int(bitrateBinding.wrappedValue)) Mbps",
                            onEditingChanged: { _ in }
                        ))
                        Text("\(Int(bitrateBinding.wrappedValue)) Mbps")
                            .font(BlitzType.label.monospacedDigit())
                            .frame(width: 70, alignment: .trailing)
                    }
                    .padding(.bottom, 4)
                }
            }
            .padding(.vertical, 12)
            .disabled(!canEdit)
            if vm.settings.savesSourceFiles {
                SettingsRowDivider()

                BlitzAdaptiveRow() {
                    SettingsRowLabel(.init(
                        title: "Source audio format",
                        detail: vm.settings.sourceAudioFormat.plainDescription
                    ))

                    SettingReset(title: "Source audio format", modified: vm.settings.sourceAudioFormat != .aac) { vm.setSourceAudioFormat(.aac) }
                    BlitzDropdown(configuration: .init(
                        title: "Source audio format",
                        selection: sourceAudioBinding,
                        options: SourceAudioFormat.allCases.map {
                            .init(value: $0, title: $0.displayName, detail: $0.plainDescription)
                        }
                    ))
                    .frame(width: 180)
                    .disabled(!canEdit)
                }
                .settingsRow()
            }
        }
    }

    private var qualityPresentation: RecordingQualityPresentation {
        RecordingQualityPresentation(settings: vm.settings)
    }

    private var audioQualityBinding: Binding<AudioQuality> {
        Binding(
            get: { vm.settings.audioQuality },
            set: { vm.setAudioQuality($0) }
        )
    }

    private var sourceAudioBinding: Binding<SourceAudioFormat> {
        Binding(
            get: { vm.settings.sourceAudioFormat },
            set: { vm.setSourceAudioFormat($0) }
        )
    }

    private var bitrateBinding: Binding<Double> {
        Binding(
            get: {
                Double(
                    vm.settings.customVideoBitrate
                        ?? vm.settings.autoVideoBitrate
                ) / 1_000_000
            },
            set: { value in
                vm.setCustomVideoBitrate(Int(value.rounded()) * 1_000_000)
            }
        )
    }
}

struct RecordingStorageEstimate {
    let settings: RecordingSettings

    var bytesPerMinute: Int64 {
        let tracks = settings.enabledSources
        var bits = 0
        if tracks.contains(.screen) { bits += settings.screenBitrate }
        if tracks.contains(.camera) { bits += settings.cameraBitrate * (1 + settings.extraCameraAngleIDs.count) }
        let audio = settings.effectiveSourceAudioFormat == .wav ? 48_000 * 24 * 2 : settings.finalAudioBitrate
        if tracks.contains(.microphone) { bits += audio * (1 + settings.extraMicrophoneIDs.count) }
        if tracks.contains(.systemAudio) { bits += audio }
        return Int64(bits) * 60 / 8
    }

    var sourceSize: String { ByteCountFormatter.string(fromByteCount: bytesPerMinute, countStyle: .file) }
}

struct SettingReset: View {
    let title: String
    let modified: Bool
    let action: () -> Void

    var body: some View {
        if modified {
            Button(action: action) { Image(systemName: "arrow.counterclockwise") }
                .blitzButton(.quiet)
                .controlSize(.mini)
                .accessibilityLabel("Reset \(title)")
                .help("Reset \(title) to its default")
        }
    }
}
