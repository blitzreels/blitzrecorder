import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LiveMicrophoneControls: View {
    let vm: RecorderViewModel
    private var mic: LiveMicrophone { vm.coordinator.studio.liveMicrophone }
    @State private var showMix = false
    @State private var confirmInstall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Virtual microphone").font(BlitzType.section)
            Text(mic.status)
                .font(BlitzType.caption)
                .foregroundStyle(mic.mix.muted || mic.mix.onBreak ? BlitzUI.secondaryText : BlitzUI.accent)
            if mic.isRunning {
                LiveMuteButton(mic: mic)
                Button(showMix ? "Hide mix" : "Show mix") { showMix.toggle() }
                    .blitzButton(.secondary)
                if showMix {
                    level(.init(title: "Microphone", key: .microphone, value: mic.mix.microphone))
                        .disabled(!mic.microphoneEnabled)
                    if !mic.microphoneEnabled { note("Microphone muted in Sources.") }
                    level(.init(title: "All Mac audio", key: .system, value: mic.mix.system))
                    note("Includes other apps and alerts. Use headphones and turn off audio monitoring in streaming apps.")
                    Button(mic.musicURL == nil ? "Choose music…" : "Change music…") { chooseMusic() }
                        .blitzButton(.secondary)
                    if let url = mic.musicURL {
                        note(url.lastPathComponent)
                        level(.init(title: "Music loop", key: .music, value: mic.mix.music))
                    }
                }
                Button("Stop virtual mic") { mic.stop() }.blitzButton(.secondary)
                note(mic.shortcutAvailable ? "⌃⌥U mutes the live mix. BRB silences all three tracks." : "⌃⌥U unavailable. Use the mute button.")
            } else {
                if !vm.isLiveOutputOn, let installer = LiveMicrophone.installer, VirtualMicrophoneOutput.findDevice() == nil {
                    Button("Open installer…") { confirmInstall = true }
                        .blitzButton(.secondary)
                        .disabled(vm.state != .idle)
                        .alert("Install BlitzRecorder Microphone?", isPresented: $confirmInstall) {
                            Button("Cancel", role: .cancel) {}
                            Button("Open Installer") {
                                guard vm.state == .idle, !vm.isLiveOutputOn else { return }
                                NSWorkspace.shared.open(installer)
                            }
                        } message: {
                            Text("Finish all recordings and streams first. The installer adds a system audio driver. Restart your Mac after installation.")
                        }
                } else if vm.isLiveOutputOn {
                    Button("Start muted") { mic.start(vm.coordinator.settings) }
                        .blitzButton(.secondary)
                } else {
                    note("Turn on Live to start the virtual microphone.")
                }
            }
            if let error = mic.error {
                Text(error).font(BlitzType.caption).foregroundStyle(BlitzUI.warning)
            }
            if mic.isRunning {
                note("Select BlitzRecorder Microphone in your streaming app. Muting keeps it connected and leaves local recording audio unchanged.")
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(BlitzType.caption).foregroundStyle(BlitzUI.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private struct Fader {
        let title: String
        let key: LiveAudioSource
        let value: Float
    }

    private func level(_ fader: Fader) -> some View {
        BlitzInspectorSlider(configuration: .init(
            title: fader.title,
            value: Binding(get: { Double(fader.value) }, set: { mic.setLevel(.init(source: fader.key, gain: Float($0))) }),
            range: 0...1, step: 0.01, valueLabel: "\(Int((fader.value * 100).rounded()))%",
            input: .percent, onEditingChanged: { _ in },
            onReset: { mic.setLevel(.init(source: fader.key, gain: fader.key == .microphone ? 1 : 0)) }
        ))
    }

    private func chooseMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            if response == .OK, let url = panel.url { mic.selectMusic(url) }
        }
    }
}

struct LiveMuteButton: View {
    let mic: LiveMicrophone

    var body: some View {
        Button {
            mic.toggleMute()
        } label: {
            Label(mic.mix.onBreak ? "BRB · Muted" : (mic.mix.muted ? "Unmute live" : "Mute live"),
                  systemImage: mic.mix.muted || mic.mix.onBreak ? "mic.slash.fill" : "mic.fill")
        }
        .blitzButton(.secondary)
        .disabled(mic.mix.onBreak)
        .help("Mute all audio to BlitzRecorder Microphone. Local recordings keep their audio.")
    }
}
