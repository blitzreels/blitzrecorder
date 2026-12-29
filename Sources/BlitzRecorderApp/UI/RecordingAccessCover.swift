import AppKit
import BlitzRecorderCore
import SwiftUI

enum FirstRecordingSetup: String, CaseIterable {
    case both = "Screen + camera"
    case screen = "Screen"
    case camera = "Camera"

    var video: Set<CaptureSource> {
        switch self {
        case .both: [.screen, .camera]
        case .screen: [.screen]
        case .camera: [.camera]
        }
    }

    func preset(for layout: CaptureLayout) -> ScenePreset {
        switch self {
        case .both: layout == .vertical ? .screenTop50 : .webcamLeft
        case .screen: .screenFullscreen
        case .camera: .webcamFullscreen
        }
    }

    static func selected(in sources: Set<CaptureSource>) -> Self? {
        let video = sources.intersection([.screen, .camera])
        return allCases.first { $0.video == video }
    }

    func sources(keepingAudioFrom sources: Set<CaptureSource>) -> Set<CaptureSource> {
        let audio: Set<CaptureSource> = self == .camera ? [.microphone] : [.microphone, .systemAudio]
        return video.union(sources.intersection(audio))
    }
}

struct RecordingAccessCover: View {
    @Bindable var vm: RecorderViewModel

    @State private var showsOptional = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selection: FirstRecordingSetup? {
        FirstRecordingSetup.selected(in: vm.settings.enabledSources)
    }

    private var accent: Color { BlitzUI.accent }

    private var sourceRows: [PermissionStatusRow] {
        vm.permissionStatusRows.filter { $0.source != nil }
    }

    private var accessibilityRow: PermissionStatusRow? {
        vm.permissionStatusRows.first { $0.source == nil }
    }

    private var orderedRows: [PermissionStatusRow] {
        let active = activeRows
        let optional = showsOptional ? [accessibilityRow].compactMap { $0 } : []
        return active.filter { !Self.needsRestart($0.source) }
            + active.filter { Self.needsRestart($0.source) } + optional
    }

    private static func needsRestart(_ source: CaptureSource?) -> Bool {
        source == .screen || source == .systemAudio
    }

    private var restartIsLastStep: Bool {
        vm.screenAccessAwaitingRestart
            && activeRows.contains { Self.needsRestart($0.source) && !$0.isGranted }
            && activeRows.filter { !Self.needsRestart($0.source) }.allSatisfy(\.isGranted)
    }

    private var activeRows: [PermissionStatusRow] {
        sourceRows.filter { $0.isActive }
    }

    private var readyCount: Int {
        activeRows.filter(\.isGranted).count
    }

    private var requiredCount: Int {
        activeRows.count
    }

    private var isReady: Bool {
        selection != nil && Self.canContinue(rows: sourceRows)
    }

    static func canContinue(rows: [PermissionStatusRow]) -> Bool {
        let activeRows = rows.filter(\.isActive)
        return !activeRows.isEmpty && activeRows.allSatisfy(\.isGranted)
    }

    private var hasAllowable: Bool {
        activeRows.contains { coverAction(for: $0) == .allow }
    }

    var body: some View {
        ZStack {
            background

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        hero
                        setup
                        permissionCard
                        statusLine
                        footer
                    }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 30)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Re-check the instant the user returns from System Settings.
            vm.refreshPermissionStatus()
        }
        .task {
            // Light poll so a grant made while the cover is up reflects without a click.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                vm.refreshPermissionStatus()
            }
        }
    }

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [
                    BlitzUI.canvasBackground,
                    BlitzUI.projectLibraryBackground
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [accent.opacity(0.12), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: BlitzUI.cardRadius, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 14, y: 8)

            VStack(spacing: 6) {
                Text("What do you want to record?")
                    .font(BlitzType.largeTitle)
                    .foregroundStyle(BlitzUI.primaryText)
                Text("Choose your inputs. You’ll see a preview before you record.")
                    .font(BlitzType.callout)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var setup: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(FirstRecordingSetup.allCases, id: \.self) { choice in
                    let layout = vm.settings.layout
                    let selected = choice == selection
                    Button {
                        vm.configureFirstRecording(choice.sources(keepingAudioFrom: vm.settings.enabledSources))
                    } label: {
                        VStack(spacing: 6) {
                            BlitzSceneLayoutThumbnail(
                                layout: layout,
                                sceneLayout: .presetLayout(choice.preset(for: layout), for: layout),
                                visibleSources: choice.video, cornerRadius: 5
                            )
                            .frame(height: 60)
                            .accessibilityHidden(true)
                            Text(choice.rawValue)
                                .font(BlitzType.label)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(BlitzSelectionButtonStyle(isSelected: selected, variant: .tile))
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
            HStack(spacing: 24) {
                Toggle("Microphone", isOn: includes(.microphone))
                if vm.settings.enabledSources.contains(.screen) {
                    Toggle("Mac audio", isOn: includes(.systemAudio))
                }
            }
            .font(BlitzType.label)
            .toggleStyle(.blitzSwitch)
        }
        .disabled(vm.isRequestingPermissions || vm.state != .idle)
    }

    private func includes(_ source: CaptureSource) -> Binding<Bool> {
        Binding(get: { vm.settings.enabledSources.contains(source) }, set: { enabled in
            var sources = vm.settings.enabledSources
            if enabled { sources.insert(source) } else { sources.remove(source) }
            vm.configureFirstRecording(sources)
        })
    }

    private var permissionCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(orderedRows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider()
                        .background(BlitzUI.controlFill)
                        .padding(.horizontal, 14)
                }
                AccessPermissionRow(
                    row: row,
                    action: coverAction(for: row),
                    accent: accent,
                    isRequesting: vm.isRequestingPermissions,
                    onTap: { performAction(for: row) },
                    onOpenSettings: vm.openScreenRecordingSettings
                )
            }
        }
        .padding(.vertical, 4)
        .blitzGlassSurface(cornerRadius: BlitzUI.surfaceRadius)
        .shadow(color: BlitzUI.deepShadow, radius: 14, y: 6)
    }

    @ViewBuilder
    private var statusLine: some View {
        Group {
            if selection == nil {
                Text("Choose a screen or camera above.")
            } else if isReady {
                Label("Your inputs are ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(accent)
            } else if restartIsLastStep {
                Text("Once Screen Recording is on in Settings, reopen BlitzRecorder to finish.")
                    .foregroundStyle(BlitzUI.secondaryText)
            } else if requiredCount > 0 {
                Text("\(readyCount) of \(requiredCount) permissions ready")
                    .foregroundStyle(BlitzUI.secondaryText)
            } else {
                Text("Select a source in BlitzRecorder to begin")
                    .foregroundStyle(BlitzUI.secondaryText)
            }
        }
        .font(BlitzType.strong)
        .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: readyCount)
    }

    private var nextAction: (title: String, symbol: String, run: () -> Void) {
        if isReady {
            let needsScreen = vm.settings.enabledSources.contains(.screen) && !vm.hasActiveScreenPickerSelection
            return (needsScreen ? "Choose a screen or window" : "Preview scene", "arrow.right", vm.startFromCover)
        }
        if restartIsLastStep { return ("Quit & Reopen", "arrow.clockwise", vm.quitAndReopen) }
        if hasAllowable { return ("Allow selected inputs", "lock.open", vm.allowAllFromCover) }
        if let row = activeRows.first(where: { coverAction(for: $0) == .openSettings }) {
            return ("Open Settings for \(row.title)", "gearshape", { performAction(for: row) })
        }
        return ("Check access", "arrow.clockwise", { vm.refreshPermissionStatus() })
    }

    private var footer: some View {
        let next = nextAction
        return VStack(spacing: 8) {
            Button(action: next.run) {
                Label(next.title, systemImage: next.symbol)
                    .font(BlitzType.headline)
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .blitzButton(.accent)
            .disabled(selection == nil || vm.isRequestingPermissions || vm.state != .idle)
            HStack(spacing: 16) {
                Button(showsOptional ? "Hide optional access" : "Optional window controls") {
                    showsOptional.toggle()
                }
                Button("Set up later", action: vm.dismissFirstRunOnboarding)
            }
            .blitzButton(.quiet)
            .controlSize(.small)
        }
    }

    private func coverAction(for row: PermissionStatusRow) -> CoverAction {
        guard let source = row.source else {
            if row.isGranted { return .granted }
            return vm.coordinator.permissionGate.hasRequestedAccessibilityAccessThisSession
                ? .openSettings : .allow
        }
        if !row.isActive { return .inactive }
        if row.isGranted { return .granted }
        switch source {
        case .screen:
            if vm.screenAccessAwaitingRestart { return .quitReopen }
            return vm.coordinator.permissionGate.hasRequestedScreenCaptureAccessThisSession
                ? .openSettings : .allow
        case .systemAudio:
            if vm.screenAccessAwaitingRestart { return .quitReopen }
            return vm.coordinator.permissionGate.hasRequestedScreenCaptureAccessThisSession
                ? .openSettings : .allow
        case .camera, .microphone:
            // notDetermined can be resolved with an in-app prompt; denied/restricted needs Settings.
            return row.status == "not determined" ? .allow : .openSettings
        }
    }

    private func performAction(for row: PermissionStatusRow) {
        guard let source = row.source else {
            switch coverAction(for: row) {
            case .allow: vm.requestAccessibilityPermission()
            case .openSettings: vm.openAccessibilitySettings()
            default: break
            }
            return
        }
        switch coverAction(for: row) {
        case .granted, .inactive:
            break
        case .allow:
            switch source {
            case .screen, .systemAudio: vm.requestScreenAccessFromCover()
            case .camera: vm.requestCameraAccessFromCover()
            case .microphone: vm.requestMicrophoneAccessFromCover()
            }
        case .openSettings:
            switch source {
            case .screen, .systemAudio: vm.openScreenRecordingSettings()
            case .camera: vm.openCameraSettings()
            case .microphone: vm.openMicrophoneSettings()
            }
        case .quitReopen:
            vm.quitAndReopen()
        }
    }
}

private enum CoverAction: Equatable {
    case granted
    case allow
    case openSettings
    case quitReopen
    case inactive
}

private struct AccessPermissionRow: View {
    let row: PermissionStatusRow
    let action: CoverAction
    let accent: Color
    let isRequesting: Bool
    let onTap: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            iconBadge

            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(BlitzType.section)
                    .foregroundStyle(action == .inactive ? BlitzUI.tertiaryText : BlitzUI.primaryText)
                Text(subtitle)
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(action == .inactive ? BlitzUI.tertiaryText : BlitzUI.secondaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private var subtitle: String {
        guard let source = row.source else {
            return row.isGranted ? "Window controls ready" : "Optional — move and resize captured windows"
        }
        switch action {
        case .inactive: return "Not in current setup"
        case .quitReopen: return "After enabling in Settings, reopen BlitzRecorder"
        default: return source.onboardingPurpose
        }
    }

    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: BlitzUI.controlRadius, style: .continuous)
                .fill(badgeColor.opacity(0.16))
            Image(systemName: row.symbol)
                .font(BlitzType.glyph(14))
                .foregroundStyle(badgeColor)
        }
        .frame(width: 34, height: 34)
    }

    private var badgeColor: Color {
        switch action {
        case .granted: return accent
        case .allow: return BlitzUI.supportingText
        case .openSettings, .quitReopen: return BlitzUI.warning
        case .inactive: return BlitzUI.tertiaryText
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch action {
        case .granted:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                Text("Granted")
            }
            .font(BlitzType.strong)
            .foregroundStyle(accent)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        case .inactive:
            EmptyView()
        case .allow:
            actionButton("Allow", icon: "lock.open")
        case .openSettings:
            actionButton("Open Settings", icon: "gearshape")
        case .quitReopen:
            HStack(spacing: 6) {
                Button("Settings…", action: onOpenSettings)
                    .blitzButton(.quiet)
                    .controlSize(.small)
                    .disabled(isRequesting)
                actionButton("Quit & Reopen", icon: "arrow.clockwise")
            }
        }
    }

    private func actionButton(_ title: String, icon: String) -> some View {
        Button(action: onTap) {
            Label(title, systemImage: icon)
        }
        .blitzButton(.secondary)
        .controlSize(.small)
        .disabled(isRequesting)
    }
}
