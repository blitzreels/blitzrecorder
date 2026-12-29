import AppKit
import SwiftUI

struct RecordingHUDActions {
    let resize: (CGSize) -> Void
    let dragChanged: () -> Void
    let dragEnded: () -> Void
}

struct RecordingHUDView: View {
    @Bindable var vm: RecorderViewModel
    @Bindable var model: RecordingHUDModel
    let controls: RecordingControls
    /// The take's live transcript and notes, shown under the controls when turned on.
    let liveNotes: LiveCallSession
    let actions: RecordingHUDActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragHovering = false

    private var hasPrompt: Bool { vm.hasRecordingControlsPrompt }
    private var isDiscreet: Bool { controls.mode != .large }

    private static let width: CGFloat = 376
    private static let liveNotesHeight: CGFloat = 320

    private var hasLiveNotes: Bool { vm.transcriptionController.isLiveNotesEnabled }
    private var showsLiveNotes: Bool { hasLiveNotes && liveNotes.isShownInRecordingControls && !isDiscreet }
    private var showsDetails: Bool { !isDiscreet }
    private var isNarrow: Bool { isDiscreet && !hasPrompt }

    var body: some View {
        VStack(spacing: 0) {
            if model.anchor.isBottom {
                if showsLiveNotes { liveNotesSection; divider }
                if showsDetails { details; divider }
                prompt
                bar
            } else {
                bar
                prompt
                if showsDetails { divider; details }
                if showsLiveNotes { divider; liveNotesSection }
            }
        }
        .frame(width: isNarrow ? nil : Self.width)
        .fixedSize()
        .background(RecordingHUDSurface())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { actions.resize($0) }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion || model.isDragging ? nil : .easeOut(duration: 0.16), value: controls.mode)
        .animation(reduceMotion || model.isDragging ? nil : .easeOut(duration: 0.16), value: showsLiveNotes)
        .animation(reduceMotion || model.isDragging ? nil : .easeOut(duration: 0.16), value: hasPrompt)
    }

    private var recorderHidden: Bool { !vm.settings.includesRecorderUI }

    private var divider: some View {
        Rectangle().fill(BlitzUI.hoverFill).frame(height: 1).padding(.horizontal, 12)
    }

    private var bar: some View {
        HStack(spacing: 4) {
            HStack(spacing: 10) {
                VStack(spacing: 3) {
                    ForEach(0..<3) { _ in
                        HStack(spacing: 3) {
                            Circle().frame(width: 3, height: 3)
                            Circle().frame(width: 3, height: 3)
                        }
                    }
                }
                .frame(width: 12, height: 18)
                .foregroundStyle(isDragHovering ? BlitzUI.primaryText : BlitzUI.secondaryText)
                .accessibilityHidden(true)
                status
                if vm.settings.enabledSources.contains(.microphone) {
                    RecordingHUDMeter(levels: vm.micLevels, isActive: vm.state == .recording)
                        .help(vm.selectedMicrophoneDisplayName)
                } else {
                    Image(systemName: BlitzSymbols.microphoneMuted)
                        .symbolVariant(.fill)
                        .font(BlitzType.glyph(11))
                        .foregroundStyle(BlitzUI.warning)
                        .accessibilityLabel("Microphone is muted")
                        .help("Your microphone is muted. Your voice isn't in this recording.")
                }
                if vm.studioCaptureSummary.skipsMacAudio {
                    Image(systemName: "speaker.slash.fill")
                        .font(BlitzType.glyph(11))
                        .foregroundStyle(BlitzUI.warning)
                        .accessibilityLabel("Mac audio is off")
                        .help("This take started without Mac audio")
                }
                if !recorderHidden {
                    Image(systemName: RecorderVisibility.symbol(hidden: false))
                        .font(BlitzType.glyph(11))
                        .foregroundStyle(BlitzUI.warning)
                        .help(RecorderVisibility.help(hidden: false))
                        .accessibilityLabel("BlitzRecorder shown in this recording")
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(isDragHovering || model.isDragging ? BlitzUI.hoverFill : .clear, in: .capsule)
            .overlay {
                RecordingHUDDragHandle(onBegan: actions.dragChanged, onEnded: actions.dragEnded)
                    .blitzCursor(model.isDragging ? .closedHand : .openHand)
                    .onHover { isDragHovering = $0 }
                    .help("\(vm.studioCaptureSummary.title) · Drag to move · \(RecordingControls.shortcutLabel) to hide")
                    .accessibilityHidden(true)
            }
            buttons
        }
        .padding(.leading, 4)
        .padding(.trailing, 5)
        .frame(height: 40)
        .contextMenu { modeMenu }
    }

    @ViewBuilder
    private var modeMenu: some View {
        ForEach(RecordingControlsMode.allCases) { mode in
            Toggle(isOn: Binding(get: { controls.mode == mode }, set: { if $0 { controls.mode = mode } })) {
                Text(mode == .hidden ? "Hidden (\(RecordingControls.shortcutLabel))" : mode.title)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 7) {
            switch vm.state {
            case .starting:
                ProgressView().controlSize(.mini)
                Text("Starting").foregroundStyle(BlitzUI.supportingText)
            case .paused:
                Image(systemName: "pause.fill")
                    .font(BlitzType.symbol(9))
                    .foregroundStyle(BlitzUI.warning)
                Text(vm.formattedElapsed).foregroundStyle(BlitzUI.warning)
            default:
                RecordingHUDDot()
                Text(vm.formattedElapsed).foregroundStyle(BlitzUI.primaryText)
            }
        }
        .font(BlitzType.section.monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(vm.state == .paused ? "Paused at \(vm.formattedElapsed)" : "Recording \(vm.formattedElapsed)")
    }

    /// The call as text, its notes and questions, kept open until hidden with the notes button.
    private var liveNotesSection: some View {
        LiveNotesView(session: liveNotes, tab: .transcript)
            .frame(height: Self.liveNotesHeight)
            .padding(12)
            .transition(.opacity)
    }

    private var pauseButton: some View {
        RecordingHUDIconButton(configuration: .init(
            symbol: vm.state == .paused ? "play.fill" : "pause.fill",
            fill: vm.state == .paused ? BlitzUI.warning.opacity(0.25) : .clear,
            help: vm.state == .paused ? "Resume" : "Pause",
            isEnabled: vm.state == .recording || vm.state == .paused,
            action: vm.togglePause
        ))
    }

    private var sizeButton: some View {
        RecordingHUDIconButton(configuration: .init(
            symbol: isDiscreet ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
            fill: .clear,
            help: isDiscreet ? "Show screen, mic and live notes" : "Make the recording controls discreet. Right-click for Hidden (\(RecordingControls.shortcutLabel)).",
            isEnabled: true,
            action: { controls.mode = isDiscreet ? .large : .discreet }
        ))
    }

    private var stopButton: some View {
        RecordingHUDIconButton(configuration: .init(
            symbol: "stop.fill", fill: BlitzUI.recordRed,
            help: "Stop recording",
            isEnabled: vm.state == .recording || vm.state == .paused,
            action: vm.primaryAction
        ))
    }

    private var buttons: some View {
        HStack(spacing: 2) {
            if hasLiveNotes && !isDiscreet {
                RecordingHUDIconButton(configuration: .init(
                    symbol: "flag", fill: .clear,
                    help: "Mark this moment (⌃⌥M from any app). It becomes a titled moment and a chapter.",
                    isEnabled: liveNotes.status == .listening,
                    action: liveNotes.mark
                ))
                RecordingHUDIconButton(configuration: .init(
                    symbol: showsLiveNotes ? "text.bubble.fill" : "text.bubble",
                    fill: showsLiveNotes ? BlitzUI.selectedFill : .clear,
                    help: showsLiveNotes ? "Hide the live transcript and notes (⌥⌘N)"
                        : "Show the live transcript and notes (⌥⌘N)",
                    isEnabled: true,
                    action: { liveNotes.isShownInRecordingControls.toggle() }
                ))
            }
            sizeButton
            pauseButton
            stopButton
        }
    }

    @ViewBuilder
    private var prompt: some View {
        if let missing = vm.unavailableScreenSourceNotice {
            promptRow {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(BlitzUI.recordRed)
                VStack(alignment: .leading, spacing: 4) {
                    Text(missing.title).foregroundStyle(BlitzUI.recordRed)
                    Text(missing.detail).foregroundStyle(BlitzUI.secondaryText)
                        .font(BlitzType.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    BlitzSourcePicker(model: ScreenCaptureSourcePickerModel(vm: vm, enabled: vm.canAdjustScreenCapture).model)
                }
            }
        } else if let notice = vm.session.diskSpaceNotice, notice.isUrgent {
            diskSpacePrompt(notice)
        } else if let notice = vm.screenSource.autoSwitchNotice {
            promptRow {
                RecordingSourceAppIcon(binding: notice)
                    .frame(width: 24, height: 24)
                Text("Switching to \(notice.applicationName ?? notice.displayName)…")
                    .foregroundStyle(BlitzUI.primaryText).lineLimit(1)
                Spacer(minLength: 0)
            }
        } else if let suggestion = vm.screenSource.suggestedScreenSource, vm.state == .recording {
            if isDiscreet {
                compactSuggestion(suggestion)
            } else {
                expandedSuggestion(suggestion)
            }
        } else if let notice = vm.session.diskSpaceNotice {
            diskSpacePrompt(notice)
        }
    }

    private func diskSpacePrompt(_ notice: RecordingDiskSpace.Notice) -> some View {
        promptRow {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(BlitzUI.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.text).foregroundStyle(BlitzUI.primaryText)
                Text("It stops and saves before the disk is full.")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !notice.isUrgent {
                Button("OK", action: vm.session.dismissDiskSpaceNotice)
                    .blitzButton(.quiet)
                    .controlSize(.small)
                    .help("Hide this until the disk is nearly full")
            }
        }
    }

    private func compactSuggestion(_ suggestion: ScreenSourceBinding) -> some View {
        promptRow {
            RecordingSourceAppIcon(binding: suggestion)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Outside the recording")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.warning)
                Text(suggestion.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(suggestion.displayName)
            }
            Spacer(minLength: 0)
            Button("Keep current", action: vm.dismissScreenSuggestion)
                .blitzButton(.quiet)
                .help("Keep recording the current window")
            Button("Switch", action: vm.acceptScreenSuggestion)
                .blitzButton(.accent)
                .help("Record \(suggestion.displayName)")
        }
        .controlSize(.small)
    }

    private func expandedSuggestion(_ suggestion: ScreenSourceBinding) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 12) {
                Label("This window isn’t being recorded", systemImage: "exclamationmark.triangle.fill")
                    .font(BlitzType.section)
                    .foregroundStyle(BlitzUI.warning)
                    .fixedSize(horizontal: false, vertical: true)
                if let current = vm.settings.screenSourceBinding {
                    Text("Still recording: \(current.displayName)")
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.primaryText)
                        .lineLimit(2)
                        .help(current.displayName)
                }
                HStack(spacing: 8) {
                    RecordingSourceAppIcon(binding: suggestion)
                        .frame(width: 32, height: 32)
                    Text(suggestion.displayName)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .lineLimit(2)
                        .help(suggestion.displayName)
                }
                HStack {
                    Button("Keep current", action: vm.dismissScreenSuggestion)
                        .blitzButton(.quiet)
                    Spacer(minLength: 8)
                    Button("Switch to this window", action: vm.acceptScreenSuggestion)
                        .blitzButton(.accent)
                }
                .controlSize(.regular)
            }
        }
        .font(BlitzType.label)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BlitzUI.warning.opacity(0.1), in: .rect(cornerRadius: BlitzUI.surfaceRadius, style: .continuous))
        .padding(4)
        .transition(.opacity)
    }

    private func promptRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
            .font(BlitzType.label)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 2) {
                if vm.settings.enabledSources.contains(.screen) {
                    RecordingHUDPickerRow(configuration: .init(
                        symbol: vm.settings.screenSourceBinding?.kind == .display ? "display" : "macwindow",
                        title: "Screen",
                        model: ScreenCaptureSourcePickerModel(vm: vm, enabled: vm.canAdjustScreenCapture).model
                    ))
                    followRow
                }
                if vm.settings.enabledSources.contains(.microphone) {
                    RecordingHUDPickerRow(configuration: .init(
                        symbol: "mic.fill", title: "Microphone",
                        model: MicrophoneSourcePickerModel(vm: vm, enabled: true).model
                    ))
                }
                visibilityRow
            }
        }
        .padding(12)
        .transition(.opacity)
    }

    private var visibilityRow: some View {
        HStack(spacing: 10) {
            Image(systemName: RecorderVisibility.symbol(hidden: recorderHidden))
                .font(BlitzType.symbol(12))
                .foregroundStyle(recorderHidden ? BlitzUI.secondaryText : BlitzUI.warning)
                .frame(width: 20)
            Text("Hide BlitzRecorder")
                .font(BlitzType.label)
                .foregroundStyle(BlitzUI.primaryText)
            Spacer(minLength: 8)
            Toggle("Hide BlitzRecorder", isOn: Binding(
                get: { recorderHidden },
                set: { vm.setRecorderUIIncluded(!$0) }
            ))
            .toggleStyle(.blitzSwitchOnly)
            .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .help(RecorderVisibility.help(hidden: recorderHidden))
    }

    private var followRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.swap")
                .font(BlitzType.symbol(12))
                .foregroundStyle(BlitzUI.secondaryText)
                .frame(width: 20)
            Text("Follow active window")
                .font(BlitzType.label)
                .foregroundStyle(BlitzUI.primaryText)
            Spacer(minLength: 8)
            Toggle("Follow active window", isOn: $vm.followsActiveWindow)
                .toggleStyle(.blitzSwitchOnly)
                .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .disabled(vm.settings.screenSourceBinding?.kind == .display)
        .help(vm.settings.screenSourceBinding?.kind == .display
            ? "You're recording a whole display, so every window is already in the video"
            : "On: switch and fit the active window automatically. Off: ask before switching.")
    }
}

/// Moves the recording controls with the mouse. `WindowDragGesture` never moved this nonactivating panel, so the
/// drag is tracked in AppKit: the first click counts even when the panel isn't key.
private struct RecordingHUDDragHandle: NSViewRepresentable {
    let onBegan: () -> Void
    let onEnded: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onBegan = onBegan
        view.onEnded = onEnded
    }

    /// Holds the mouse from press to release, so a lost mouse-up can never leave the controls following the cursor.
    final class HandleView: NSView {
        var onBegan: () -> Void = {}
        var onEnded: () -> Void = {}

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let startMouse = NSEvent.mouseLocation
            let startOrigin = window.frame.origin
            var isMoving = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]),
                  next.type == .leftMouseDragged,
                  NSEvent.pressedMouseButtons & 1 == 1 {
                let mouse = NSEvent.mouseLocation
                let dx = mouse.x - startMouse.x
                let dy = mouse.y - startMouse.y
                if !isMoving {
                    guard hypot(dx, dy) >= 3 else { continue }
                    isMoving = true
                    onBegan()
                }
                window.setFrameOrigin(NSPoint(x: (startOrigin.x + dx).rounded(), y: (startOrigin.y + dy).rounded()))
            }
            if isMoving { onEnded() }
        }
    }
}

/// Circular corners, not continuous: the bar's ends must be true half circles so the round stop button sits
/// concentric in them.
private struct RecordingHUDSurface: View {
    private let shape = RoundedRectangle(cornerRadius: 20, style: .circular)

    var body: some View {
        shape
            .fill(.regularMaterial)
            .overlay { shape.fill(BlitzUI.glassTint) }
            .overlay { BlitzEdgeHighlight(shape: shape) }
    }
}

private struct RecordingSourceAppIcon: View {
    let binding: ScreenSourceBinding

    var body: some View {
        Group {
            if let icon = ScreenSourceCatalog.appIcon(for: binding) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: binding.kind == .display ? "display" : "macwindow")
                    .foregroundStyle(BlitzUI.secondaryText)
            }
        }
        .accessibilityHidden(true)
    }
}
