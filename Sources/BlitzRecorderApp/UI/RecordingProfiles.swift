import SwiftUI

struct RecordingProfile: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    let setup: RecordingSetup
}

struct RecordingSetup: Codable, Equatable {
    let sceneID: UUID?
    let layout: CaptureLayout
    let scene: RecordingSceneSnapshot
    let enabled: Set<CaptureSource>
    let hidden: Set<CaptureSource>
    let resolution: String
    let fps: Int
    let format: String
    let bitrate: Int?
    let quality: String
    let audioFormat: String
    let microphoneGain: Double
    let systemGain: Double
    let cursor: Bool
    let privacy: ChromePrivacy.Options
    let cameraGrade: CameraColorGrade
    let cameraRadius: CGFloat
    let removeBackground: Bool
    let countdown: Int
    let transcribe: Bool
    let controls: String
    let destination: String

    struct Input {
        let settings: RecordingSettings
        let sceneID: UUID?
        let countdown: Int
        let transcribe: Bool
        let controls: RecordingControlsMode
        let destination: AfterRecordingDestination
    }

    init(_ input: Input) {
        let settings = input.settings
        var snapshot = RecordingSceneSnapshot(settings: settings)
        snapshot.selectedCameraID = nil
        snapshot.usesPickedScreenContent = false
        snapshot.selectedDisplayID = nil
        snapshot.screenSourceBinding = .display(id: nil)
        snapshot.screenCrop = nil
        snapshot.screenSourceAspectRatio = nil
        scene = snapshot
        sceneID = input.sceneID
        layout = settings.layout
        enabled = settings.enabledSources
        hidden = settings.hiddenSources
        resolution = settings.outputResolution.rawValue
        fps = settings.framesPerSecond
        format = settings.outputVideoFormat.rawValue
        bitrate = settings.customVideoBitrate
        quality = settings.audioQuality.rawValue
        audioFormat = settings.sourceAudioFormat.rawValue
        microphoneGain = settings.microphoneGain
        systemGain = settings.systemAudioGain
        cursor = settings.includeCursor
        privacy = settings.chromePrivacy
        cameraGrade = settings.cameraGrade
        cameraRadius = settings.cameraCornerRadius
        removeBackground = settings.removesCameraBackgroundAfterRecording
        countdown = input.countdown
        transcribe = input.transcribe
        controls = input.controls.rawValue
        destination = input.destination.rawValue
    }

    var summary: String {
        let sources = CaptureSource.allCases.filter { enabled.contains($0) }.map(\.rawValue)
        let flags = [privacy.enabled ? "Chrome blur on" : "Chrome blur off", transcribe ? "Transcript on" : "Transcript off"]
        return (["\(resolution) · \(fps) fps", layout.rawValue] + sources + flags).joined(separator: " · ")
    }

    func applying(to current: RecordingSettings) -> RecordingSettings {
        var next = scene.applying(to: current)
        next.layout = layout
        next.enabledSources = enabled
        next.hiddenSources = hidden
        next.canvasBackgroundStyle = scene.canvasBackgroundStyle
        next.canvasBackgroundAnimated = scene.canvasBackgroundAnimated
        next.canvasPadding = scene.canvasPadding
        next.screenCornerRadius = scene.screenCornerRadius
        next.screenShadowEnabled = scene.screenShadowEnabled
        next.cameraContentMode = scene.cameraContentMode
        next.cameraShadowEnabled = scene.cameraShadowEnabled
        next.cameraCornerRadius = cameraRadius
        next.outputResolution = OutputResolution(rawValue: resolution) ?? current.outputResolution
        next.framesPerSecond = RecordingSettings.supportedFrameRates.contains(fps) ? fps : current.framesPerSecond
        next.outputVideoFormat = OutputVideoFormat(rawValue: format) ?? current.outputVideoFormat
        next.customVideoBitrate = bitrate
        next.audioQuality = AudioQuality(rawValue: quality) ?? current.audioQuality
        next.sourceAudioFormat = SourceAudioFormat(rawValue: audioFormat) ?? current.sourceAudioFormat
        next.microphoneGain = microphoneGain
        next.systemAudioGain = systemGain
        next.includeCursor = cursor
        next.chromePrivacy = privacy
        next.cameraGrade = cameraGrade
        next.removesCameraBackgroundAfterRecording = removeBackground
        return next
    }
}

extension RecorderViewModel {
    var canApplyProfile: Bool {
        state == .idle && coordinator.state == .idle && session.countdownTask == nil
            && !isLiveOutputOn && !coordinator.isSwitchingScreenSource
    }

    func applyProfile(_ setup: RecordingSetup) {
        guard canApplyProfile else { return }
        cancelScreenSplitPreview()
        cancelSideSplitPreview()
        guard coordinator.studio.restoreProfile(setup) else {
            detailMessage = "The saved scene is unavailable. Save a new profile with the current scene."
            return
        }
        sceneLibraryRevision += 1
        setCountdownSeconds(setup.countdown)
        if transcriptionController.isAutomaticEnabled != setup.transcribe {
            transcriptionController.isAutomaticEnabled = setup.transcribe
        }
        if let mode = RecordingControlsMode(rawValue: setup.controls) { RecordingControls.shared.mode = mode }
        if let destination = AfterRecordingDestination(rawValue: setup.destination) {
            UserDefaults.standard.set(destination.rawValue, forKey: AfterRecordingPreference.key)
        }
        syncSettingsAfterSceneChange()
    }
}

struct RecordingProfiles: View {
    @Bindable var vm: RecorderViewModel
    let compact: Bool
    @Environment(\.compactStudioToolbar) private var toolbarIsCompact
    @AppStorage("recording.profiles.v1") private var stored = Data()
    @AppStorage(AfterRecordingPreference.key) private var destination = AfterRecordingDestination.editor
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: RecordingProfile?
    @State private var deleting: RecordingProfile?
    @State private var error: String?

    private var profiles: [RecordingProfile] {
        (try? JSONDecoder().decode([RecordingProfile].self, from: stored)) ?? []
    }

    private var current: RecordingSetup {
        RecordingSetup(.init(settings: vm.settings, sceneID: vm.selectedSceneID,
                             countdown: vm.session.countdownSeconds, transcribe: vm.transcriptionController.isAutomaticEnabled,
                             controls: RecordingControls.shared.mode, destination: destination))
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(_ items: [RecordingProfile]) {
        do {
            if !stored.isEmpty { _ = try JSONDecoder().decode([RecordingProfile].self, from: stored) }
            stored = try JSONEncoder().encode(items)
        }
        catch { self.error = error.localizedDescription }
    }

    private func saveName() {
        let title = cleanName
        guard !title.isEmpty, vm.selectedSceneID != nil else { return }
        var items = profiles
        if let index = items.firstIndex(where: { $0.id == renaming?.id }) {
            items[index].name = title
        } else {
            items.append(.init(id: UUID(), name: title, setup: current))
        }
        save(items)
    }

    private var menu: [BlitzMenuEntry] {
        let setup = current
        var entries: [BlitzMenuEntry] = profiles.map { profile in
            .item(.init(title: profile.name, subtitle: profile.setup.summary, systemImage: BlitzSymbols.scenes,
                        isSelected: profile.setup == setup, isEnabled: vm.canApplyProfile,
                        action: { vm.applyProfile(profile.setup) }))
        }
        entries.append(.item(.init(title: "Save current setup…", systemImage: "plus", isEnabled: vm.selectedSceneID != nil, action: { startNaming(nil) })))
        if compact {
            entries.append(.item(.init(title: "Manage profiles", systemImage: "gearshape", action: { vm.showSettings(.recording) })))
        }
        return entries
    }

    private func startNaming(_ profile: RecordingProfile?) {
        name = profile?.name ?? ""
        renaming = profile
        naming = true
    }

    var body: some View {
        Group {
            if compact {
                BlitzGlassMenu(trigger: .borderless, entries: menu, menuWidth: 318) {
                    HStack(spacing: 0) {
                        StudioToolbarIcon(name: BlitzSymbols.scenes, color: BlitzUI.secondaryText)
                        if !toolbarIsCompact {
                            Text("Profiles")
                                .font(BlitzType.label)
                                .foregroundStyle(BlitzUI.primaryText)
                                .fixedSize()
                                .padding(.trailing, 10)
                        }
                    }
                }
                .accessibilityLabel("Recording profiles")
                .help("Switch or save a recording profile")
            } else {
                profileList
            }
        }
        .alert(renaming == nil ? "Save recording profile" : "Rename profile", isPresented: $naming) {
            TextField("Profile name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: saveName)
                .disabled(cleanName.isEmpty || profiles.contains {
                    $0.id != renaming?.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
                })
        } message: {
            Text("Save the current scene, sources, quality, effects, countdown and transcription. Devices, windows and folders stay on this Mac’s current selection.")
        }
        .alert("Remove this profile?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { profile in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { save(profiles.filter { $0.id != profile.id }) }
        }
        .alert("Couldn’t save profiles", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private var profileList: some View {
        let setup = current
        let items = profiles
        return VStack(spacing: 0) {
            BlitzAdaptiveRow() {
                SettingsRowLabel(.init(title: "Recording profiles",
                    detail: "Reuse this setup with your current devices and folders."))
                Button("Save profile…", systemImage: "plus") { startNaming(nil) }
                    .disabled(vm.selectedSceneID == nil)
                    .blitzButton(.secondary)
                    .controlSize(.small)
            }
            .settingsRow()
            ForEach(items) { profile in
                SettingsRowDivider()
                HStack {
                    SettingsRowLabel(.init(title: profile.name, detail: profile.setup.summary))
                    Spacer(minLength: 4)
                    if profile.setup == setup {
                        Label("Active", systemImage: "checkmark").font(BlitzType.label).foregroundStyle(BlitzUI.accent)
                    } else {
                        Button("Apply") { vm.applyProfile(profile.setup) }.blitzButton(.secondary)
                            .disabled(!vm.canApplyProfile)
                    }
                    BlitzInlineActions(entries: [
                        .item(.init(title: "Rename", systemImage: BlitzSymbols.rename, action: { startNaming(profile) })),
                        .item(.init(title: "Remove", systemImage: BlitzSymbols.delete, isDestructive: true,
                                    action: { deleting = profile }))
                    ]).labelStyle(.iconOnly)
                    .accessibilityLabel("Manage \(profile.name)")
                }
                .controlSize(.small)
                .settingsRow()
            }
        }
    }
}
