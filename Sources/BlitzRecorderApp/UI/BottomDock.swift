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
        HStack(spacing: 12) {
            RecorderSceneStrip(vm: vm, density: style.density)
                .frame(minWidth: BlitzControlMetrics.prominentDockHeight * 1.5)
            RecordingActionRow(vm: vm)
                .environment(\.blitzDockIsCompact, style.isCompact)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .dockGlass()
        .shadow(color: BlitzUI.elevationShadow, radius: 16, y: 6)
    }
}

private extension View {
    func dockGlass() -> some View {
        padding(8)
            .blitzGlass(cornerRadius: BlitzUI.surfaceRadius + 4)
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
                    .help(vm.recordingBlockerDetail ?? blocker)
                }
            case .starting:
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 40, height: 40)
                SessionStatusText(title: vm.sessionProgressTitle, detail: vm.sessionProgressDetail)
            case .recording, .paused:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        transportStatus
                        screenSwitchButton
                        LiveOutputButton(vm: vm)
                        RecordButton(vm: vm)
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            transportStatus
                            RecordButton(vm: vm)
                        }
                        HStack(spacing: 8) {
                            screenSwitchButton
                            LiveOutputButton(vm: vm)
                        }
                    }
                }
            case .finishing:
                FinishingProgressStatus(
                    title: vm.sessionProgressTitle,
                    detail: vm.sessionProgressDetail,
                    progress: vm.sessionProgressValue,
                    percent: vm.sessionProgressLabel,
                    startedAt: vm.session.finishingStartedAt
                )
            }
        }
        .frame(minHeight: BlitzControlMetrics.prominentDockHeight)
    }

    private var transportStatus: some View {
        HStack(spacing: 8) {
            PauseButton(vm: vm)
            TransportDivider()
            ElapsedTimeText(isPaused: vm.state == .paused, elapsed: vm.formattedElapsed)
        }
    }

    @ViewBuilder
    private var screenSwitchButton: some View {
        if vm.settings.enabledSources.contains(.screen) {
            DockActionButton(
                title: "Screen",
                systemImage: BlitzSymbols.screen,
                help: "Change the recorded display or window without stopping"
            ) {
                showsScreenPicker = true
            }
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
/// Styled like a scene tile in its own well, so it reads as part of the dock rather than a loose button.
private struct LiveOutputButton: View {
    @Bindable var vm: RecorderViewModel
    @Environment(\.blitzDockIsCompact) private var isCompact

    private var isSending: Bool { vm.isLiveOutputOn && vm.liveOutputNotice == nil }

    var body: some View {
        if vm.canGoLive {
            Button {
                vm.setLiveOutputOn(!vm.isLiveOutputOn)
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(BlitzType.glyph(isCompact ? 17 : 15))
                        .frame(height: isCompact ? 34 : 26)
                        .overlay(alignment: .topTrailing) {
                            if isSending {
                                BlitzStatusDot(tone: .live, diameter: 6)
                                    .offset(x: 5, y: 2)
                                    .accessibilityHidden(true)
                            }
                        }
                    if !isCompact {
                        Text("Live")
                            .font(BlitzType.control(11))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: 50, height: 50)
            }
            .buttonStyle(BlitzSelectionButtonStyle(isSelected: vm.isLiveOutputOn, variant: .tile))
            .padding(RecorderSceneStrip.wellPadding)
            .background(BlitzUI.insetWell, in: .rect(cornerRadius: BlitzControlMetrics.dockRadius, style: .continuous))
            .accessibilityLabel(vm.isLiveOutputOn ? "Live, on" : "Live")
            .accessibilityAddTraits(vm.isLiveOutputOn ? [.isSelected] : [])
            .help(vm.isLiveOutputOn
                  ? "Stop sending this scene to BlitzRecorder Camera"
                  : "Send this scene to BlitzRecorder Camera for LIVE Studio, OBS or Zoom, without recording")
        }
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

private struct TransportDivider: View {
    var body: some View {
        Rectangle()
            .fill(BlitzUI.selectedFill)
            .frame(width: 1, height: 26)
            .padding(.horizontal, 2)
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
