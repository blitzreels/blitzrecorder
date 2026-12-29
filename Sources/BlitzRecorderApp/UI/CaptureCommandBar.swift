import BlitzRecorderCore
import SwiftUI

extension EnvironmentValues {
    @Entry var compactStudioToolbar = false
    /// Wide enough for every setting to say its state in words and still leave the output capsule centred.
    @Entry var studioToolbarShowsStates = false
}

struct CaptureCommandBar: View {
    @Bindable var vm: RecorderViewModel
    let compactInputs: Bool
    @State private var showsInputs = false
    @State private var compact = true
    @State private var showsStates = false

    var body: some View {
        StudioToolbarLayout(spacing: 12) {
            HStack(spacing: 10) {
                if compactInputs {
                    Button("Inputs", systemImage: "slider.horizontal.3") {
                        showsInputs.toggle()
                    }
                    .blitzButton(.secondary)
                    .controlSize(.small)
                    .help("Screen, camera, microphone and Mac audio")
                    .popover(isPresented: $showsInputs, arrowEdge: .bottom) {
                        SourcesSidebar(vm: vm).frame(width: 280, height: 520)
                    }
                }
                if vm.libraryActions.folderRecordTarget != nil {
                    FolderRecordTargetChip(vm: vm)
                        .frame(maxWidth: compact ? 136 : 220, alignment: .leading)
                } else if !compactInputs {
                    Text("Studio").font(BlitzType.section).foregroundStyle(BlitzUI.primaryText)
                }
            }
            StudioOutputCapsule(vm: vm)
            HStack(spacing: 4) {
                if LaunchEvent.active != nil {
                    Button {
                        vm.toggleLaunchOverlay()
                    } label: {
                        LaunchMark()
                            .opacity(vm.settings.launchOverlay.visible ? 1 : 0.5)
                            .frame(width: 26, height: 28)
                    }
                    .blitzButton(vm.settings.launchOverlay.visible ? .secondary : .quiet)
                    .controlSize(.small)
                    .disabled(!vm.canSwitchScene)
                    .accessibilityLabel(vm.settings.launchOverlay.visible ? "Hide Product Hunt" : "Show Product Hunt")
                    .help("Show or hide Product Hunt in this scene. Click the overlay to edit it.")
                }
                RecordingProfiles(vm: vm, compact: true)
                GuidesChip(vm: vm)
                RecorderVisibilityMenu(vm: vm)
                Button {
                    vm.showsStudioInspector.toggle()
                } label: {
                    StudioToolbarIcon(name: "sidebar.right", color: vm.showsStudioInspector ? BlitzUI.accent : BlitzUI.secondaryText)
                }
                .blitzButton(.quiet)
                .controlSize(.small)
                .help(vm.showsStudioInspector ? "Hide inspector" : "Show layout, effects and background")
                .accessibilityLabel(vm.showsStudioInspector ? "Hide inspector" : "Show inspector")
            }
        }
        .environment(\.compactStudioToolbar, compact)
        .environment(\.studioToolbarShowsStates, showsStates)
        .onChange(of: compactInputs && vm.isStudioOnScreen) { _, available in
            if !available { showsInputs = false }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 1040 } action: { compact = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1320 } action: { showsStates = $0 }
    }
}

/// Leading, centre and trailing groups at their natural widths. The centre group sits in the middle when there
/// is room and slides aside rather than overlap, the way an NSToolbar centres its items.
private struct StudioToolbarLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: proposal.width ?? ideal, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[0]))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(sizes[2]))
        let lowest = bounds.minX + sizes[0].width + spacing
        let highest = bounds.maxX - sizes[2].width - spacing - sizes[1].width
        let centered = bounds.midX - sizes[1].width / 2
        let x = highest < lowest ? lowest : min(max(centered, lowest), highest)
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[1]))
    }
}

// MARK: - Toolbar buttons

struct StudioToolbarIcon: View {
    let name: String
    let color: Color

    var body: some View {
        Image(systemName: name)
            .font(BlitzType.symbol(14))
            .foregroundStyle(color)
            .frame(width: 32, height: 28)
    }
}

/// A toolbar setting that says its current state in words, "Guides · Framing", like Riverside's
/// "Live stream · off". Opens its choices; never a bare switch or a coloured icon to decode.
struct StudioStateChip: View {
    @Environment(\.compactStudioToolbar) private var compact
    @Environment(\.studioToolbarShowsStates) private var showsStates
    struct Configuration {
        let symbol: String
        let name: String
        let state: String
        /// The one word that stands for the setting while there is no room for name and state.
        let short: String
        let tone: Tone
        let isPresented: Bool
        let action: () -> Void
    }

    enum Tone {
        case quiet
        case active
        case warning
    }

    let configuration: Configuration

    private var symbolColor: Color {
        switch configuration.tone {
        case .quiet: BlitzUI.secondaryText
        case .active: BlitzUI.accent
        case .warning: BlitzUI.warning
        }
    }

    var body: some View {
        Button(action: configuration.action) {
            HStack(spacing: 6) {
                Image(systemName: configuration.symbol)
                    .font(BlitzType.symbol(12))
                    .foregroundStyle(symbolColor)
                    .accessibilityHidden(true)
                if !compact && !showsStates {
                    Text(configuration.short)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.primaryText)
                }
                if showsStates {
                    Text(configuration.name)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.primaryText)
                    Text(configuration.state)
                        .font(BlitzType.label)
                        .foregroundStyle(configuration.tone == .warning ? BlitzUI.warning : BlitzUI.secondaryText)
                    Image(systemName: "chevron.down")
                        .font(BlitzType.symbol(9))
                        .foregroundStyle(BlitzUI.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
        }
        .buttonStyle(BlitzMenuTriggerStyle(isPresented: configuration.isPresented, variant: .borderless))
    }
}

/// Preview guides, never recorded: the framing grid and, for vertical video, the app safe zones.
private struct GuidesChip: View {
    @Bindable var vm: RecorderViewModel
    @AppStorage(ShortFormSafeZone.preferenceKey) private var showsSafeZones = false
    @State private var isPresented = false

    private var showsSafeZoneOption: Bool { vm.settings.layout == .vertical }
    private var showsFraming: Bool { vm.settings.showsRuleOfThirdsOverlay }
    private var showsZones: Bool { showsSafeZoneOption && showsSafeZones }

    private var state: String {
        switch (showsFraming, showsZones) {
        case (true, true): "Framing, safe zones"
        case (true, false): "Framing"
        case (false, true): "Safe zones"
        case (false, false): "Off"
        }
    }

    var body: some View {
        StudioStateChip(configuration: .init(
            symbol: "squareshape.split.3x3",
            name: "Guides",
            state: state,
            short: "Guides",
            tone: showsFraming || showsZones ? .active : .quiet,
            isPresented: isPresented,
            action: { isPresented.toggle() }
        ))
        .help("Guides on the preview. They are never recorded.")
        .accessibilityLabel("Guides, \(state)")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            BlitzMenuList(entries: entries, width: 280, maxHeight: BlitzMenuList.adaptiveMaxHeight) {
                isPresented = false
            }
        }
    }

    private var entries: [BlitzMenuEntry] {
        var entries: [BlitzMenuEntry] = [
            .section("Guides · never recorded"),
            .item(.init(title: "Framing guide", subtitle: "Eyes on the top line of the 3×3 grid",
                        systemImage: "squareshape.split.3x3", isSelected: showsFraming,
                        action: { vm.setRuleOfThirds(!showsFraming) }))
        ]
        if showsSafeZoneOption {
            entries.append(.item(.init(title: "App safe zones", subtitle: "Where TikTok, Reels and Shorts put buttons",
                                       systemImage: "iphone", isSelected: showsSafeZones,
                                       action: { showsSafeZones.toggle() })))
        }
        return entries
    }
}

// MARK: - Output capsule

/// Format · quality · readiness, in one capsule. Each part opens its own popover.
private struct StudioOutputCapsule: View {
    @Bindable var vm: RecorderViewModel

    var body: some View {
        StudioToolbarCapsule {
            FormatSegment(vm: vm)
            CapsuleSeparator()
            QualitySegment(vm: vm)
            CapsuleSeparator()
            ReadinessSegment(vm: vm)
        }
    }
}

/// A toolbar group on one quiet fill, its radius concentric with the borderless buttons inside it.
struct StudioToolbarCapsule<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .padding(2)
            .background {
                RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous)
                    .fill(BlitzUI.quietFill)
                    .overlay { BlitzEdgeHighlight(cornerRadius: BlitzUI.cardRadius) }
            }
            .fixedSize()
    }
}

private struct CapsuleSeparator: View {
    var body: some View {
        Rectangle()
            .fill(BlitzUI.separator)
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }
}

/// One part of the output capsule: a borderless trigger, its radius concentric with the capsule's.
private struct CapsuleSegment<Label: View>: View {
    let isPresented: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 10)
                .frame(height: 28)
        }
        .buttonStyle(BlitzMenuTriggerStyle(isPresented: isPresented, variant: .borderless))
    }
}

private struct FormatSegment: View {
    @Environment(\.compactStudioToolbar) private var compact
    @Bindable var vm: RecorderViewModel
    @State private var isPresented = false

    private var layout: CaptureLayout { vm.settings.layout }
    private var isLocked: Bool { vm.state != .idle }

    var body: some View {
        CapsuleSegment(isPresented: isPresented, action: { isPresented.toggle() }) {
            HStack(spacing: 7) {
                Image(systemName: layout.symbolName)
                    .font(BlitzType.symbol(12))
                    .foregroundStyle(BlitzUI.accent)
                if !compact {
                    Text(layout.formatName)
                        .font(BlitzType.strong)
                        .foregroundStyle(BlitzUI.primaryText)
                }
                Text(layout.ratioTitle)
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .monospacedDigit()
            }
            .lineLimit(1)
            .opacity(isLocked ? 0.6 : 1)
        }
        .disabled(isLocked)
        .help(isLocked ? "Format is set for this recording" : "Choose the video format")
        .accessibilityLabel("Format, \(layout.formatTitle)")
        .onChange(of: isLocked) { if isLocked { isPresented = false } }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            FormatPicker(selection: layout) { choice in
                vm.setLayout(choice)
                isPresented = false
            }
        }
    }
}

/// Three formats as pictures of their frame. Where each one is used shows on hover.
private struct FormatPicker: View {
    let selection: CaptureLayout
    let choose: (CaptureLayout) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Format")
                .font(BlitzType.headline)
                .foregroundStyle(BlitzUI.primaryText)
            HStack(alignment: .top, spacing: 6) {
                ForEach(CaptureLayout.allCases, id: \.self) { layout in
                    tile(layout)
                }
            }
        }
        .padding(14)
    }

    private func tile(_ layout: CaptureLayout) -> some View {
        let isSelected = layout == selection
        let shape = RoundedRectangle(cornerRadius: BlitzUI.controlRadius / 2, style: .continuous)
        return Button { choose(layout) } label: {
            VStack(spacing: 8) {
                shape
                    .fill(isSelected ? BlitzUI.accent.opacity(0.22) : BlitzUI.quietFill)
                    .overlay { shape.strokeBorder(isSelected ? BlitzUI.accent : BlitzUI.strongStroke, lineWidth: 1.5) }
                    .frame(width: 44 * layout.aspectRatio, height: 44)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 2) {
                    Text(layout.formatName)
                        .font(BlitzType.strong)
                        .foregroundStyle(BlitzUI.primaryText)
                    Text(layout.ratioTitle)
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .monospacedDigit()
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .frame(width: 96)
            .contentShape(.rect)
        }
        .buttonStyle(BlitzSelectionButtonStyle(isSelected: isSelected, variant: .tile))
        .help("For \(layout.formatUse)")
        .accessibilityLabel(layout.formatTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct QualitySegment: View {
    @Bindable var vm: RecorderViewModel
    @State private var isPresented = false

    private var isLocked: Bool { vm.state != .idle }

    var body: some View {
        CapsuleSegment(isPresented: isPresented, action: { isPresented.toggle() }) {
            HStack(spacing: 5) {
                Text(vm.settings.outputResolution.displayName)
                    .font(BlitzType.strong)
                    .foregroundStyle(BlitzUI.primaryText)
                Text("\(vm.settings.framesPerSecond) fps")
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
            .monospacedDigit()
            .lineLimit(1)
            .opacity(isLocked ? 0.6 : 1)
        }
        .disabled(isLocked)
        .help(isLocked ? "Quality is set for this recording" : "Choose resolution and frame rate")
        .accessibilityLabel("Recording quality, \(RecordingQualityPresentation(settings: vm.settings).controlLabel)")
        .onChange(of: isLocked) { if isLocked { isPresented = false } }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            qualityPopover
        }
    }

    private var qualityPopover: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Quality")
                    .font(BlitzType.headline)
                    .foregroundStyle(BlitzUI.primaryText)
                Text(resolutionDimensions)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .monospacedDigit()
            }

            VStack(alignment: .leading, spacing: 8) {
                BlitzUI.sectionLabel("Resolution")
                BlitzSegmentedPicker(configuration: .init(
                    title: "Recording resolution",
                    options: OutputResolution.allCases,
                    selection: Binding(get: { vm.settings.outputResolution }, set: { vm.setResolution($0) }),
                    label: { $0.displayName }
                ))
            }

            VStack(alignment: .leading, spacing: 8) {
                BlitzUI.sectionLabel("Frame rate")
                BlitzSegmentedPicker(configuration: .init(
                    title: "Frame rate",
                    options: RecordingSettings.supportedFrameRates,
                    selection: Binding(get: { vm.settings.framesPerSecond }, set: { vm.setFrameRate($0) }),
                    label: { "\($0) fps" }
                ))
            }
        }
        .disabled(vm.state != .idle)
        .padding(16)
        .frame(width: 288)
    }

    private var resolutionDimensions: String {
        let dimensions = vm.settings.outputResolution.dimensions(for: vm.settings.layout)
        return "\(dimensions.width) × \(dimensions.height) pixels"
    }
}

// MARK: - Readiness

struct StudioCaptureSummary {
    struct Request {
        let requested: RecordingSettings
        let active: RecordingSettings?
        let screenAccess: Bool
    }

    let settings: RecordingSettings
    let skipsMacAudio: Bool

    init(_ request: Request) {
        var effective = request.active ?? RecordingStartSettings.effective(
            request.requested, hasScreenCaptureAccess: request.screenAccess
        )
        effective.hiddenSources = request.requested.hiddenSources
        settings = effective
        skipsMacAudio = RecordingStartGate.skippedSystemAudio(
            requested: request.requested.enabledSources, effective: effective.enabledSources
        )
    }

    var sources: [CaptureSource] {
        [CaptureSource.screen, .camera, .microphone, .systemAudio].filter(settings.enabledSources.contains)
    }

    var isMicrophoneMuted: Bool { !settings.enabledSources.contains(.microphone) }

    /// What a running take is not recording, the voice first.
    var missingSoundNote: String? {
        if isMicrophoneMuted { return "Mic muted" }
        return skipsMacAudio ? "Mac audio off" : nil
    }

    var title: String {
        let names = sources.map { source in
            switch source {
            case .screen: return "Screen"
            case .camera:
                let count = settings.recordedExtraCameraAngleIDs.count + 1
                return count == 1 ? "Camera" : "\(count) cameras"
            case .microphone:
                let count = settings.recordedExtraMicrophoneIDs.count + 1
                return count == 1 ? "Mic" : "\(count) mics"
            case .systemAudio: return "Mac audio"
            }
        }
        return names.isEmpty ? "No inputs" : names.joined(separator: " + ")
    }

    func detail(for source: CaptureSource) -> String? {
        if source == .systemAudio, skipsMacAudio { return "Mac audio off · Screen Recording access required" }
        guard settings.enabledSources.contains(source) else {
            return source.isAudioSource ? "Muted · not recorded" : "Not recorded"
        }
        guard !source.isAudioSource, settings.hiddenSources.contains(source) else { return nil }
        return settings.savesSourceFiles ? "Hidden · saved separately" : "Hidden · absent from this scene"
    }

    var output: String {
        settings.savesSourceFiles ? "Source tracks saved" : "Final video only"
    }
}

private struct ReadinessSegment: View {
    @Bindable var vm: RecorderViewModel
    @State private var isPresented = false

    var body: some View {
        let status = StudioReadiness(vm: vm)
        let summary = status.summary
        CapsuleSegment(isPresented: isPresented, action: {
            if let fix = status.fix {
                vm.resolveSourceReadiness(fix)
            } else {
                isPresented.toggle()
            }
        }) {
            HStack(spacing: 7) {
                status.indicator
                if status.kind == .ready {
                    ViewThatFits(in: .horizontal) {
                        Text(status.title).font(BlitzType.strong).fixedSize()
                        HStack(spacing: 8) {
                            ForEach(summary.sources, id: \.self) { source in
                                Image(systemName: source.symbolName).font(BlitzType.symbol(12))
                            }
                        }
                    }
                    .frame(maxWidth: 220)
                } else {
                    Text(status.title)
                        .font(status.isTimer ? BlitzType.strong.monospacedDigit() : BlitzType.strong)
                        .foregroundStyle(status.titleColor)
                        .truncationMode(.tail)
                        .frame(maxWidth: 206)
                }
                if let detail = status.detail {
                    Text(detail)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.secondaryText)
                }
            }
            .lineLimit(1)
        }
        .help(status.fix.map { "\($0.title). Click to fix it." } ?? "\(summary.title) · \(summary.output). Review inputs.")
        .accessibilityLabel("Status, \(status.title)")
        .contextMenu {
            Button("Show every input") { isPresented = true }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ReadinessChecklist(vm: vm, summary: summary)
        }
    }
}

@MainActor
private struct StudioReadiness {
    enum Kind {
        case recording, paused, starting, waiting, ready, problems
    }

    let summary: StudioCaptureSummary
    let kind: Kind
    let title: String
    let detail: String?
    /// A lone problem with a fix: the capsule names it and clicking fixes it, instead of "1 to fix".
    var fix: SourceReadinessNotice.Action?

    init(vm: RecorderViewModel) {
        summary = vm.studioCaptureSummary
        switch vm.state {
        case .recording:
            (kind, title, detail) = (.recording, vm.formattedElapsed, summary.missingSoundNote ?? "Recording")
        case .paused:
            (kind, title, detail) = (.paused, vm.formattedElapsed, "Paused")
        case .starting:
            let countdown = vm.session.countdownRemaining.map { "Starting in \($0)" }
            (kind, title, detail) = (.starting, countdown ?? "Starting…", nil)
        case .finishing:
            (kind, title, detail) = (.starting, "Saving…", nil)
        case .idle:
            let problems = vm.studioReadinessProblems
            if let countdown = vm.session.countdownRemaining {
                (kind, title, detail) = (.starting, "Starting in \(countdown)", nil)
            } else if problems.blocking.count == 1, let only = problems.blocking.first, let action = only.action {
                (kind, title, detail) = (.problems, only.title, nil)
                fix = action
            } else if !problems.blocking.isEmpty {
                let count = problems.blocking.count
                (kind, title, detail) = (.problems, count == 1 ? "1 to fix" : "\(count) to fix", nil)
            } else if !problems.waiting.isEmpty {
                (kind, title, detail) = (.waiting, "Getting ready", nil)
            } else {
                (kind, title, detail) = summary.sources.isEmpty
                    ? (.problems, "Choose an input", nil)
                    : (.ready, summary.title, summary.isMicrophoneMuted ? "Mic muted" : nil)
            }
        }
    }

    var isTimer: Bool { kind == .recording || kind == .paused }

    var titleColor: Color {
        kind == .problems || summary.skipsMacAudio ? BlitzUI.warning : BlitzUI.primaryText
    }

    @ViewBuilder
    var indicator: some View {
        switch kind {
        case .recording: BlitzStatusDot(tone: .recording, diameter: 8)
        case .paused: Image(systemName: "pause.fill").font(BlitzType.glyph(9)).foregroundStyle(BlitzUI.secondaryText)
        case .starting, .waiting: ProgressView().controlSize(.mini)
        case .ready: BlitzStatusDot(tone: .ready, diameter: 8)
        case .problems: BlitzStatusDot(tone: .warning, diameter: 8)
        }
    }
}

extension RecorderViewModel {
    var studioCaptureSummary: StudioCaptureSummary {
        let active = state == .recording || state == .paused ? coordinator.activeTakeSettings : nil
        let needsAccess = active == nil && settings.enabledSources.contains(.systemAudio)
        return StudioCaptureSummary(.init(
            requested: settings,
            active: active,
            screenAccess: !needsAccess || isPersistentScreenCaptureAccessActive
        ))
    }

    /// Readiness notices for every input that is on, without duplicates, split into problems you fix and
    /// devices that are still starting.
    var studioReadinessProblems: (blocking: [SourceReadinessNotice], waiting: [SourceReadinessNotice]) {
        var seen = Set<String>()
        var notices = [CaptureSource.screen, .camera, .microphone, .systemAudio]
            .compactMap { sourceReadinessNotice($0) }
            .filter { seen.insert($0.title).inserted }
        if state == .idle {
            let missingCameras = cameraAngles.filter { !$0.isConnected && settings.recordedExtraCameraAngleIDs.contains($0.deviceID) }
            let missingMics = microphoneTracks.filter { !$0.isConnected && settings.recordedExtraMicrophoneIDs.contains($0.deviceID) }
            for name in missingCameras.map(\.name) + missingMics.map(\.name) {
                notices.append(.init(title: "\(name) unplugged", detail: "Reconnect or remove this input.",
                                     action: nil, isWaiting: false, severity: .warning))
            }
        }
        return (notices.filter { !$0.isWaiting }, notices.filter(\.isWaiting))
    }
}

/// Every input with what it records and whether it is ready, and the fix when it is not.
private struct ReadinessChecklist: View {
    @Bindable var vm: RecorderViewModel
    let summary: StudioCaptureSummary

    private struct Row: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let value: String
        let notice: SourceReadinessNotice?
        let isOff: Bool
        let isMissing: Bool
    }

    private struct SourceRow {
        let id: String
        let source: CaptureSource
        let title: String
        let value: String
    }

    private var rows: [Row] {
        var rows: [Row] = []
        let screenName = vm.hasActiveScreenPickerSelection ? vm.selectedScreenSourceDisplayName : "Nothing picked"
        rows.append(row(.init(id: "screen", source: .screen, title: "Screen", value: screenName)))
        rows.append(row(.init(id: "camera", source: .camera, title: vm.mainCameraTitle, value: vm.selectedCameraDisplayName)))
        rows += vm.cameraAngles.filter { summary.settings.recordedExtraCameraAngleIDs.contains($0.deviceID) }.map { angle in
            Row(id: "angle-\(angle.deviceID)", symbol: BlitzSymbols.camera, title: angle.name, value: angle.deviceName,
                notice: nil, isOff: false, isMissing: !angle.isConnected)
        }
        rows.append(row(.init(id: "microphone", source: .microphone, title: vm.mainMicrophoneTitle,
                              value: vm.selectedMicrophoneDisplayName)))
        rows += vm.microphoneTracks.filter { summary.settings.recordedExtraMicrophoneIDs.contains($0.deviceID) }.map { track in
            Row(id: "mic-\(track.deviceID)", symbol: BlitzSymbols.microphone, title: track.name, value: track.deviceName,
                notice: nil, isOff: false, isMissing: !track.isConnected)
        }
        rows.append(row(.init(id: "system-audio", source: .systemAudio, title: "Mac audio", value: "Sound from your apps")))
        return rows
    }

    private func row(_ request: SourceRow) -> Row {
        let isOff = !summary.sources.contains(request.source)
        return Row(
            id: request.id,
            symbol: isOff ? request.source.mutedSymbolName : request.source.symbolName,
            title: request.title,
            value: summary.detail(for: request.source) ?? request.value,
            notice: vm.sourceReadinessNotice(request.source),
            isOff: isOff,
            isMissing: false
        )
    }

    private var heading: String {
        switch vm.state {
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .starting, .finishing: return "Getting ready"
        case .idle:
            if summary.sources.isEmpty && !summary.skipsMacAudio { return "Choose an input" }
            if !vm.studioReadinessProblems.waiting.isEmpty { return "Checking inputs" }
            let count = vm.studioReadinessProblems.blocking.count
            return count == 0 ? "Ready to record" : count == 1 ? "1 thing to fix" : "\(count) things to fix"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(heading)
                    .font(BlitzType.headline)
                    .foregroundStyle(BlitzUI.primaryText)
                Text(summary.output)
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.secondaryText)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    rowView(row)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.symbol)
                .font(BlitzType.symbol(13))
                .foregroundStyle(row.isOff ? BlitzUI.tertiaryText : BlitzUI.secondaryText)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(BlitzType.label)
                    .foregroundStyle(row.isOff ? BlitzUI.secondaryText : BlitzUI.primaryText)
                Text(row.notice?.title ?? (row.isMissing ? "\(row.value) · unplugged" : row.value))
                    .font(BlitzType.caption)
                    .foregroundStyle(row.notice.map { $0.isWaiting ? BlitzUI.secondaryText : BlitzUI.warning }
                        ?? (row.isMissing ? BlitzUI.warning : BlitzUI.secondaryText))
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            trailing(row)
        }
        .frame(minHeight: 38)
        .help(row.notice?.detail ?? "")
    }

    @ViewBuilder
    private func trailing(_ row: Row) -> some View {
        if let notice = row.notice {
            if let action = notice.action {
                Button(action.shortTitle) { vm.resolveSourceReadiness(action) }
                    .blitzButton(.secondary)
                    .controlSize(.small)
                    .disabled(vm.isRequestingPermissions)
                    .help(action.title)
            } else if notice.isWaiting {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(BlitzType.glyph(11))
                    .foregroundStyle(notice.color)
            }
        } else if row.isMissing {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(BlitzType.glyph(11))
                .foregroundStyle(BlitzUI.warning)
        } else if !row.isOff {
            Image(systemName: "checkmark.circle.fill")
                .font(BlitzType.glyph(13))
                .foregroundStyle(BlitzUI.accent)
                .accessibilityLabel("Ready")
        }
    }
}

#if DEBUG
#Preview("Format picker") {
    FormatPicker(selection: .horizontal) { _ in }
        .background(BlitzUI.panelBackground)
}
#endif
