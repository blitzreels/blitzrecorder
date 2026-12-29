import AppKit
import SwiftUI

struct BottomDock: View {
    @Bindable var vm: RecorderViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            if vm.state == .idle, let recovery = vm.lastRecoveryOutput {
                RecoveryAvailableView(vm: vm, recovery: recovery)
                    .floatingRecordingNotice()
            }
            if vm.coordinator.studio.liveMicrophone.isRunning {
                LiveMuteButton(mic: vm.coordinator.studio.liveMicrophone)
                    .controlSize(.small)
            }
            if vm.isLiveOutputOn, let notice = vm.liveOutputNotice {
                LiveOutputNotice(text: notice)
                    .floatingRecordingNotice()
            }
            if let reset = vm.recentSceneReset {
                SceneResetNotice(sceneName: reset.sceneName, undo: vm.undoSceneReset)
                    .floatingRecordingNotice()
            } else if !vm.canSwitchScene, vm.state == .idle {
                DockNotice(symbol: "lock", text: "Scenes are locked while the take saves")
                    .floatingRecordingNotice()
            }

            ViewThatFits(in: .horizontal) {
                dockRow(.init(density: .labeled, isCompact: false))
                    .fixedSize(horizontal: true, vertical: false)
                dockRow(.init(density: .pictures, isCompact: false))
                    .fixedSize(horizontal: true, vertical: false)
                dockRow(.init(density: .pictures, isCompact: true))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.state)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.canStartRecording)
    }
}

private extension BottomDock {
    struct RowStyle {
        let density: RecorderSceneStrip.Density
        let isCompact: Bool
    }

    func dockRow(_ style: RowStyle) -> some View {
        HStack(spacing: 8) {
            RecorderSceneStrip(vm: vm, density: style.density)
                .frame(minWidth: RecorderSceneStrip.height * 1.5)
                .dockSurface()
            RecordingActionRow(vm: vm)
                .environment(\.blitzDockIsCompact, style.isCompact)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }
}

extension View {
    /// One floating piece of the dock: the scene strip, a key or a status.
    func dockSurface() -> some View {
        blitzGlass(cornerRadius: RecorderSceneStrip.radius)
            .shadow(color: BlitzUI.elevationShadow, radius: 16, y: 6)
    }
}

private extension View {

    /// Progress or a blocker shown in place of keys, at their height.
    func dockStatus() -> some View {
        padding(.horizontal, 14)
            .frame(height: RecorderSceneStrip.height)
            .dockSurface()
    }

    func floatingRecordingNotice() -> some View {
        padding(8)
            .padding(.trailing, 4)
            .blitzGlass(cornerRadius: BlitzUI.surfaceRadius + 4)
            .shadow(color: BlitzUI.elevationShadow, radius: 18, y: 8)
    }
}

private struct RecordingActionRow: View {
    @Bindable var vm: RecorderViewModel
    @State private var showsScreenPicker = false

    var body: some View {
        HStack(spacing: 8) {
            switch vm.state {
            case .idle:
                LiveOutputButton(vm: vm)
                RecordButton(vm: vm)

                if let blocker = vm.dockRecordingBlockerSummary, vm.lastRecoveryOutput == nil {
                    Button(action: vm.primaryAction) {
                        Label(blocker, systemImage: "exclamationmark.circle.fill")
                            .font(BlitzType.captionEmphasis)
                            .foregroundStyle(BlitzUI.warning)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 150, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .dockStatus()
                    .help(vm.recordingBlockerDetail ?? blocker)
                }
            case .starting:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    SessionStatusText(title: vm.sessionProgressTitle, detail: vm.sessionProgressDetail)
                }
                .dockStatus()
            case .recording, .paused:
                PauseButton(vm: vm)
                screenSwitchButton
                LiveOutputButton(vm: vm)
                RecordButton(vm: vm)
            case .finishing:
                FinishingProgressStatus(
                    title: vm.sessionProgressTitle,
                    detail: vm.sessionProgressDetail,
                    progress: vm.sessionProgressValue,
                    percent: vm.sessionProgressLabel,
                    startedAt: vm.session.finishingStartedAt
                )
                .dockStatus()
            }
        }
    }

    @ViewBuilder
    private var screenSwitchButton: some View {
        if vm.settings.enabledSources.contains(.screen) {
            DockKey(configuration: .init(
                title: "Screen",
                symbol: BlitzSymbols.screen,
                isOn: false,
                help: "Change the recorded display or window without stopping",
                action: { showsScreenPicker = true }
            ))
            .popover(isPresented: $showsScreenPicker, arrowEdge: .bottom) {
                BlitzSourcePickerPopover(
                    model: ScreenCaptureSourcePickerModel(vm: vm, enabled: vm.canAdjustScreenCapture).model,
                    dismiss: { showsScreenPicker = false }
                )
            }
        }
    }

}

/// Publishes the scene as BlitzRecorder Camera for LIVE Studio, OBS or Zoom, with or without recording.
private struct LiveOutputButton: View {
    @Bindable var vm: RecorderViewModel

    private var isSending: Bool { vm.isLiveOutputOn && vm.liveOutputNotice == nil }

    var body: some View {
        if vm.canGoLive {
            DockKey(configuration: .init(
                title: "Live",
                symbol: "dot.radiowaves.left.and.right",
                isOn: vm.isLiveOutputOn,
                help: vm.isLiveOutputOn
                    ? "Stop sending this scene to BlitzRecorder Camera"
                    : "Send this scene to BlitzRecorder Camera for LIVE Studio, OBS or Zoom, without recording",
                action: { vm.setLiveOutputOn(!vm.isLiveOutputOn) }
            ))
            .overlay(alignment: .top) {
                if isSending {
                    BlitzStatusDot(tone: .live, diameter: 6)
                        .offset(x: 14, y: 14)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(vm.isLiveOutputOn ? "Live, on" : "Live")
            .accessibilityAddTraits(vm.isLiveOutputOn ? [.isSelected] : [])
        }
    }
}

/// One key of the dock: an icon over its name on glass, as tall as the scene strip.
struct DockKey: View {
    struct Configuration {
        let title: String
        let symbol: String
        let isOn: Bool
        let help: String
        let action: () -> Void
    }

    let configuration: Configuration
    @Environment(\.blitzDockIsCompact) private var isCompact

    var body: some View {
        Button(action: configuration.action) {
            VStack(spacing: 6) {
                Image(systemName: configuration.symbol)
                    .font(BlitzType.glyph(16))
                    .frame(height: 20)
                if !isCompact {
                    Text(configuration.title)
                        .font(BlitzType.label)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(configuration.isOn ? BlitzUI.accent : BlitzUI.supportingText)
            .frame(width: isCompact ? 52 : 66, height: RecorderSceneStrip.height)
            .contentShape(.rect(cornerRadius: RecorderSceneStrip.radius))
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: false, variant: .key(cornerRadius: RecorderSceneStrip.radius)))
        .dockSurface()
        .accessibilityLabel(configuration.title)
        .help(configuration.help)
    }
}

/// What BlitzRecorder Camera still waits for, floating above the dock so the dock itself never changes width.
private struct LiveOutputNotice: View {
    let text: String

    var body: some View {
        DockNotice(symbol: "dot.radiowaves.left.and.right", text: text)
    }
}

/// One line floating above the dock: what just happened or why something is unavailable.
private struct DockNotice: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(BlitzType.captionEmphasis)
            .foregroundStyle(BlitzUI.supportingText)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 360, alignment: .leading)
    }
}

/// A reset scene, with Undo while it is still recent.
private struct SceneResetNotice: View {
    let sceneName: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            DockNotice(symbol: "arrow.counterclockwise", text: "\(sceneName) reset to its default layout")
            Button("Undo", action: undo)
                .blitzButton(.quiet)
                .controlSize(.small)
        }
    }
}

struct DockActionButton: View {
    let title: String
    let systemImage: String
    var help: String? = nil
    let action: () -> Void
    @Environment(\.blitzDockIsCompact) private var isCompact

    var body: some View {
        Button(action: action) {
            label
                .font(BlitzType.captionEmphasis)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
        }
        .blitzButton(.secondary)
        .controlSize(.small)
        .help(help ?? title)
    }

    @ViewBuilder
    private var label: some View {
        if isCompact {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: systemImage)
        }
    }
}

#if DEBUG
@MainActor
private func bottomDockPreviewModel() -> RecorderViewModel {
    let suiteName = "BlitzRecorder.BottomDockPreview.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let coordinator = RecorderCoordinator(
        accessController: AccessController(defaults: defaults),
        defaults: defaults
    )
    let vm = RecorderViewModel(coordinator: coordinator, previewStage: PreviewStageView())
    vm.lastExportedURL = URL(fileURLWithPath: "/Volumes/harddrive/recordings/video-exa.mov")
    vm.lastExportedSourceTakeURL = URL(fileURLWithPath: "/Volumes/harddrive/recordings/sources/video-exa")
    return vm
}

#Preview("Recording controls - compact") {
    let vm = bottomDockPreviewModel()
    vm.state = .recording
    return RecordingActionRow(vm: vm)
        .frame(width: 320)
        .padding(16)
        .background(BlitzUI.canvasBackground)
        .preferredColorScheme(.dark)
}

#Preview("Paused controls - compact") {
    let vm = bottomDockPreviewModel()
    vm.state = .paused
    return RecordingActionRow(vm: vm)
        .frame(width: 320)
        .padding(16)
        .background(BlitzUI.canvasBackground)
        .preferredColorScheme(.dark)
}

#Preview("Dock — wide") {
    BottomDock(vm: bottomDockPreviewModel())
        .padding(16)
        .frame(width: 900)
        .background(BlitzUI.canvasBackground)
}

#Preview("Dock — narrow") {
    BottomDock(vm: bottomDockPreviewModel())
        .padding(16)
        .frame(width: 380)
        .background(BlitzUI.canvasBackground)
}
#endif
