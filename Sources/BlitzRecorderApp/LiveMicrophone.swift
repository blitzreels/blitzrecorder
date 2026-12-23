import AppKit
import AVFoundation
import Carbon.HIToolbox
import Observation

@MainActor
@Observable
final class LiveMicrophone {
    private(set) var isRunning = false
    private(set) var mix = LiveAudioMix()
    private(set) var shortcutAvailable = false
    private(set) var musicURL: URL?
    private(set) var error: String?
    private(set) var microphoneEnabled = false
    private var selectedID: String?
    @ObservationIgnored private var currentSettings = RecordingSettings()
    @ObservationIgnored private let mixer = LiveAudioMixer()
    @ObservationIgnored private var output: VirtualMicrophoneOutput?
    private var inputs: [LiveAudioSource: LiveAudioInput] = [:]
    @ObservationIgnored private var identifiers: [LiveAudioSource: UUID] = [:]
    @ObservationIgnored private let shortcut = GlobalHotKey(.init(keyCode: UInt32(kVK_ANSI_U), modifiers: GlobalHotKey.controlOption))
    @ObservationIgnored private var monitor: Timer?

    var status: String {
        if !isRunning { return "Off" }
        if mix.onBreak { return "BRB · All audio muted" }
        if mix.muted { return "All audio muted" }
        return inputs.isEmpty ? "No active sources" : "Live mix unmuted"
    }

    static let installer = Bundle.main.url(forResource: "BlitzRecorderMicrophone", withExtension: "pkg")
    /// The driver is installed on this Mac or this build carries its installer. Without either there is nothing to start.
    static let isAvailable = installer != nil || VirtualMicrophoneOutput.findDevice() != nil

    func follow(_ settings: RecordingSettings) {
        let onBreak = settings.selectedScenePreset == .pause
        let enabled = settings.enabledSources.contains(.microphone)
        let changed = selectedID != settings.selectedMicrophoneID ||
            MicrophoneDeviceSelection.usesIPhoneCompanion(currentSettings) != MicrophoneDeviceSelection.usesIPhoneCompanion(settings)
        currentSettings = settings
        guard changed || enabled != microphoneEnabled || onBreak != mix.onBreak else { return }
        microphoneEnabled = enabled
        mix.onBreak = onBreak
        selectedID = settings.selectedMicrophoneID
        if changed { remove(.microphone) }
        update()
    }

    func start(_ settings: RecordingSettings) {
        guard !isRunning else { return }
        follow(settings)
        mix.muted = true
        mixer.apply(mix)
        guard let device = VirtualMicrophoneOutput(mixer: mixer) else {
            error = "Stop Live, install the latest microphone driver, then restart your Mac."
            return
        }
        error = nil
        output = device
        isRunning = true
        shortcut.register { [weak self] in self?.toggleMute() }
        shortcutAvailable = shortcut.isRegistered
        monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if self.output?.isConnected != true {
                    self.stop()
                    self.error = "Virtual microphone disconnected. Reconnect before unmuting."
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        mix.muted = true
        mixer.apply(mix)
        isRunning = false
        monitor?.invalidate()
        monitor = nil
        shortcut.unregister()
        shortcutAvailable = false
        for source in LiveAudioSource.allCases { remove(source) }
        output = nil
        error = nil
    }

    func toggleMute() {
        guard isRunning, !mix.onBreak else { return }
        mix.muted.toggle()
        if !mix.muted { error = nil }
        update()
    }

    struct Level {
        let source: LiveAudioSource
        let gain: Float
    }

    func setLevel(_ level: Level) {
        let gain = min(1, max(0, level.gain))
        switch level.source {
        case .microphone: mix.microphone = gain
        case .system: mix.system = gain
        case .music: mix.music = gain
        }
        update()
    }

    func selectMusic(_ url: URL) {
        remove(.music)
        musicURL = url
        if mix.music == 0 { mix.music = 0.2 }
        update()
    }

    private func remove(_ source: LiveAudioSource) {
        identifiers[source] = nil
        inputs.removeValue(forKey: source)?.stop()
        mixer.flush(source)
    }

    private func update() {
        guard isRunning else { return }
        var active = mix
        if !microphoneEnabled { active.microphone = 0 }
        mixer.apply(active)
        for source in LiveAudioSource.allCases {
            if active.gain(source) == 0 {
                if inputs[source] != nil && (source != .music || mix.music == 0) { remove(source) }
            } else if inputs[source] == nil {
                startInput(source)
            }
        }
    }

    private func startInput(_ source: LiveAudioSource) {
        let id = UUID()
        let input = LiveAudioInput(.init(source: source, mixer: mixer) { [weak self] message in
            Task { @MainActor in
                guard let self, self.identifiers[source] == id else { return }
                self.remove(source)
                self.error = message
            }
        })
        switch source {
        case .microphone:
            guard !MicrophoneDeviceSelection.preferredIsMissing(settings: currentSettings),
                  !MicrophoneDeviceSelection.conflictsWithIPhoneCompanion(settings: currentSettings),
                  let device = MicrophoneDeviceSelection.selectedMicrophone(settings: currentSettings) else {
                error = "Choose a connected physical microphone in Sources."
                return
            }
            input.startMicrophone(device)
        case .system:
            Task { await input.startSystem() }
        case .music:
            guard let musicURL else { return }
            input.startMusic(musicURL)
        }
        inputs[source] = input
        identifiers[source] = id
    }
}
