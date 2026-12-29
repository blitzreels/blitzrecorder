import SwiftUI

struct PauseButton: View {
    @Bindable var vm: RecorderViewModel

    var body: some View {
        DockKey(configuration: .init(
            title: helpText,
            symbol: symbol,
            isOn: false,
            help: helpText,
            action: vm.togglePause
        ))
        .disabled(!isEnabled)
    }

    private var symbol: String {
        vm.state == .paused ? "play.fill" : "pause.fill"
    }

    private var helpText: String {
        vm.state == .paused ? "Resume" : "Pause"
    }

    private var isEnabled: Bool {
        vm.state == .recording || vm.state == .paused
    }
}

extension EnvironmentValues {
    /// Set by the dock when space is tight: controls drop their titles instead of wrapping onto a second row.
    @Entry var blitzDockIsCompact = false
}

struct RecordButton: View {
    @Bindable var vm: RecorderViewModel
    @Environment(\.blitzDockIsCompact) private var isCompact

    var body: some View {
        Button {
            vm.primaryAction()
        } label: {
            VStack(spacing: 5) {
                recordGlyph
                    .frame(height: 20)
                if !isCompact || !showsElapsed {
                    Text(actionTitle)
                        .font(BlitzType.strong)
                }
                if showsElapsed {
                    Text(vm.formattedElapsed)
                        .font(BlitzType.label.monospacedDigit())
                        .opacity(vm.state == .paused ? 0.6 : 0.9)
                }
            }
            .foregroundStyle(.white)
            .frame(width: isCompact ? 64 : 88, height: RecorderSceneStrip.height)
            .background(fill, in: .rect(cornerRadius: RecorderSceneStrip.radius, style: .continuous))
            .contentShape(.rect(cornerRadius: RecorderSceneStrip.radius))
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: false, variant: .key(cornerRadius: RecorderSceneStrip.radius)))
        .shadow(color: BlitzUI.recordGlow, radius: 14, y: 5)
        .shadow(color: BlitzUI.elevationShadow, radius: 16, y: 6)
        .opacity(dimmed ? 0.5 : 1)
        .disabled(!enabled)
        .accessibilityLabel(actionTitle)
        .help(vm.recordingBlockerDetail ?? helpText)
    }

    private var showsElapsed: Bool { vm.state == .recording || vm.state == .paused }

    private var fill: AnyShapeStyle {
        guard BlitzUI.finish == .glow else { return AnyShapeStyle(BlitzUI.recordRed) }
        return AnyShapeStyle(LinearGradient(colors: [BlitzUI.recordRedHighlight, BlitzUI.recordRed],
                                            startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder
    private var recordGlyph: some View {
        switch vm.state {
        case .idle where vm.session.countdownRemaining != nil:
            Image(systemName: "xmark")
                .font(BlitzType.glyph(13))
                .foregroundStyle(.white)
        case .idle:
            Circle()
                .fill(.white)
                .frame(width: 18, height: 18)
        case .recording, .paused:
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(.white)
                .frame(width: 15, height: 15)
        case .starting:
            ProgressView()
                .controlSize(.small)
        case .finishing:
            ProgressView()
                .controlSize(.small)
        }
    }

    private var helpText: String {
        switch vm.state {
        case .idle: return "Start recording"
        case .recording, .paused: return "Stop recording"
        case .starting: return "Please wait"
        case .finishing: return "Saving…"
        }
    }

    private var actionTitle: String {
        switch vm.state {
        case .idle: return vm.session.countdownRemaining == nil ? "Record" : "Cancel"
        case .recording, .paused: return "Stop"
        case .starting: return "Starting"
        case .finishing: return "Saving"
        }
    }

    private var dimmed: Bool {
        switch vm.state {
        case .idle, .recording, .paused: return false
        case .starting, .finishing: return true
        }
    }

    private var enabled: Bool {
        switch vm.state {
        case .idle: return true
        case .recording, .paused: return true
        case .starting, .finishing: return false
        }
    }
}
