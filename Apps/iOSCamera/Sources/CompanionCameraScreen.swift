import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI
import UIKit

/// Everything the camera tab shows, derived once from the store so each state can be previewed.
struct CompanionCameraPresentation: Equatable {
    struct Pairing: Equatable {
        let code: String
        let connection: RemoteCameraConnectionState
        let step: CompanionPairingStep
        let macName: String?
    }

    enum Stage: Equatable {
        case pairing(Pairing)
        case ready
        case preparing
        case recording(elapsed: String)
        case stopping
        case sending(fraction: Double?)
        case saved
        case failed(message: String)
    }

    let isMacConnected: Bool
    let isStandaloneRecording: Bool
    let isStandalonePaused: Bool
    let standaloneMomentCount: Int
    let cameraAuthorizationDenied: Bool
    let stage: Stage
    let macName: String?
    let captureFacts: String?
    let warning: String?
    let statusBanner: String?
    let waitingClipCount: Int
    let lastSavedClip: CameraPendingRecording?
    let availableLenses: [RemoteCameraLens]
    let selectedLens: RemoteCameraLens
    let framingGuide: StandaloneFramingGuide
    let supportsTorch: Bool
    let isTorchOn: Bool
    let teleprompter: StandaloneTeleprompterSettings
    let isTeleprompterScrolling: Bool
    let teleprompterResetToken: Int
    let studioHUD: RemoteCameraStudioHUD?

    var isPairing: Bool {
        if case .pairing = stage { return true }
        return false
    }

    var isRecording: Bool {
        switch stage {
        case .preparing, .recording, .stopping: true
        default: false
        }
    }

    var isPaused: Bool {
        if isStandaloneRecording {
            return isStandalonePaused
        }
        return isRecording && studioHUD?.isPaused == true
    }

    var effectiveTeleprompterText: String? {
        if let macPrompt = studioHUD?.teleprompterText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !macPrompt.isEmpty {
            return macPrompt
        }
        if teleprompter.isEnabled {
            let text = teleprompter.trimmedText
            return text.isEmpty ? nil : text
        }
        return nil
    }

    var effectiveTeleprompterSize: RemoteCameraTeleprompterSize {
        studioHUD?.teleprompterSize ?? teleprompter.size
    }
}

struct CompanionCameraActions {
    let startRecording: () -> Void
    let stop: () -> Void
    let togglePause: () -> Void
    let markMoment: () -> Void
    let selectLens: (RemoteCameraLens) -> Void
    let flipLens: () -> Void
    let toggleTorch: () -> Void
    let openTeleprompter: () -> Void
    let toggleTeleprompterScroll: () -> Void
    let resetTeleprompterScroll: () -> Void
    let openCameraControls: () -> Void
    let openClips: () -> Void
    let saveLastClipToPhotos: () -> Void
    let dismissLastClipBanner: () -> Void
    let openSystemSettings: () -> Void
    let approveMac: () -> Void
    let useCode: () -> Void
    let declineMac: () -> Void
    let findMac: () -> Void
    let showDetails: () -> Void
}

struct CompanionCameraOverlay: View {
    let presentation: CompanionCameraPresentation
    let actions: CompanionCameraActions
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let cropRect = activeCropRect(for: proxy.size), !presentation.isPairing {
                    CompanionSceneCropGuide(cropRect: cropRect)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                if presentation.isRecording {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            presentation.isPaused ? BlitzUI.warning : BlitzUI.recordRed,
                            lineWidth: 4
                        )
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                VStack(spacing: 10) {
                    topBar
                    if let prompt = presentation.effectiveTeleprompterText {
                        CompanionTeleprompterCard(configuration: .init(
                            text: prompt,
                            size: presentation.effectiveTeleprompterSize,
                            isScrolling: presentation.isTeleprompterScrolling,
                            pointsPerSecond: presentation.teleprompter.speed.pointsPerSecond,
                            resetToken: presentation.teleprompterResetToken,
                            isMacManaged: presentation.studioHUD?.teleprompterText != nil,
                            onToggleScroll: actions.toggleTeleprompterScroll,
                            onReset: actions.resetTeleprompterScroll,
                            onEdit: actions.openTeleprompter
                        ))
                        .frame(maxWidth: 520)
                    }
                    Spacer(minLength: 16)
                    bottomContent
                        .frame(maxWidth: 480)
                        .frame(maxWidth: .infinity, alignment: isLandscape ? .trailing : .center)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        .animation(.easeOut(duration: 0.15), value: presentation)
    }

    private func activeCropRect(for containerSize: CGSize) -> RemoteCameraNormalizedRect? {
        if let macCrop = presentation.studioHUD?.cropRect {
            return macCrop
        }
        return presentation.framingGuide.normalizedCropRect(for: containerSize)
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            statusBar
                .lineLimit(1)
                .layoutPriority(1)
            if let hud = presentation.studioHUD, !presentation.isPairing {
                CompanionMicMeterPill(
                    level: hud.micLevel,
                    isMuted: hud.isMicMuted,
                    isClipping: hud.isMicClipping
                )
            }
            Spacer(minLength: 4)
            if !presentation.isRecording {
                if presentation.supportsTorch {
                    Button(action: actions.toggleTorch) {
                        Image(systemName: presentation.isTorchOn ? "bolt" : "bolt.slash")
                    }
                    .blitzButton(presentation.isTorchOn ? .accent : .secondary)
                    .accessibilityLabel(presentation.isTorchOn ? "Turn off camera light" : "Turn on camera light")
                }
                Button(action: actions.openTeleprompter) {
                    Image(systemName: "text.alignleft")
                }
                .blitzButton(presentation.effectiveTeleprompterText != nil ? .accent : .secondary)
                .accessibilityLabel("Teleprompter")

                Button(action: actions.openCameraControls) {
                    Image(systemName: "slider.horizontal.3")
                }
                .blitzButton(.secondary)
                .accessibilityLabel("Camera controls")
            }
            Button(action: actions.showDetails) {
                Image(systemName: presentation.isMacConnected ? "laptopcomputer.and.iphone" : "macbook")
            }
            .blitzButton(presentation.isMacConnected ? .accent : .secondary)
            .accessibilityLabel(presentation.isMacConnected ? "Mac connected" : "Pair with Mac")
        }
    }

    private var statusBar: some View {
        Group {
            switch presentation.stage {
            case .recording(let elapsed):
                CompanionStatusLabel(
                    text: presentation.isPaused ? "PAUSED  \(elapsed)" : "REC  \(elapsed)",
                    tone: presentation.isPaused ? .warning : .recording
                )
                .font(BlitzType.numeric)
            case .preparing:
                CompanionStatusLabel(text: "Starting", tone: .recording)
            default:
                if presentation.isMacConnected {
                    CompanionStatusLabel(text: presentation.macName ?? "Mac Connected", tone: .live)
                } else {
                    CompanionStatusLabel(
                        text: presentation.captureFacts ?? "Ready",
                        tone: .ready
                    )
                }
            }
        }
        .font(BlitzType.label)
        .foregroundStyle(BlitzUI.primaryText)
        .padding(.horizontal, 14)
        .frame(minHeight: BlitzControlMetrics.height(.regular))
        .blitzGlass(cornerRadius: BlitzUI.cardRadius)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var bottomContent: some View {
        switch presentation.stage {
        case .pairing(let pairing):
            CompanionPairingCard(pairing: pairing, actions: actions)
        case .recording:
            recordingControls
        case .preparing, .stopping, .sending, .saved, .failed:
            statusCard
        case .ready:
            readyControls
        }
    }

    private var readyControls: some View {
        VStack(spacing: 12) {
            if presentation.cameraAuthorizationDenied {
                permissionDeniedCard
            } else {
                if let warning = presentation.warning {
                    warningBanner(warning)
                }
                if let savedClip = presentation.lastSavedClip {
                    savedClipToast(savedClip)
                } else if let banner = presentation.statusBanner {
                    infoBanner(banner)
                }
                lensBar
                HStack(spacing: 10) {
                    if presentation.waitingClipCount > 0 {
                        Button(action: actions.openClips) {
                            Label("\(presentation.waitingClipCount)", systemImage: BlitzSymbols.library)
                        }
                        .blitzButton(.secondary)
                        .controlSize(.large)
                        .accessibilityLabel("Open \(presentation.waitingClipCount) saved clips")
                    }
                    Button(action: actions.startRecording) {
                        Label("Record", systemImage: "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.record)
                    .controlSize(.extraLarge)
                    .accessibilityIdentifier("standalone-record-button")

                    if presentation.availableLenses.contains(.frontWide), presentation.availableLenses.count > 1 {
                        Button(action: actions.flipLens) {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                        }
                        .blitzButton(.secondary)
                        .controlSize(.large)
                        .accessibilityLabel("Switch front and back camera")
                    }
                }
                if presentation.isMacConnected, let macName = presentation.macName {
                    Text("Paired with \(macName) · Record here or from your Mac")
                        .font(BlitzType.caption)
                        .foregroundStyle(BlitzUI.onMediaSecondaryText)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    private var lensBar: some View {
        HStack(spacing: 8) {
            ForEach(presentation.availableLenses, id: \.self) { lens in
                Button {
                    actions.selectLens(lens)
                } label: {
                    Text(StandaloneCameraControlsSheet.shortLensTitle(lens))
                        .frame(minWidth: 36)
                }
                .blitzButton(presentation.selectedLens == lens ? .accent : .secondary)
                .controlSize(.small)
            }
            if presentation.framingGuide != .off {
                Text(presentation.framingGuide.displayName)
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.onMediaSecondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .blitzGlass(cornerRadius: BlitzUI.controlRadius)
            }
        }
    }

    private var permissionDeniedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Camera Access Needed", systemImage: "exclamationmark.triangle.fill")
                .font(BlitzType.title)
                .foregroundStyle(BlitzUI.warning)
            Text("Allow Camera access in iOS Settings to preview and record video takes on this device.")
                .font(BlitzType.body)
                .foregroundStyle(BlitzUI.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: actions.openSystemSettings) {
                Label("Open Settings", systemImage: "gear")
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(.accent)
            .controlSize(.large)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private func savedClipToast(_ clip: CameraPendingRecording) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Clip saved · \(clip.byteCountLabel)", systemImage: "checkmark.circle.fill")
                    .font(BlitzType.label)
                    .foregroundStyle(BlitzUI.accent)
                Spacer()
                Button(action: actions.dismissLastClipBanner) {
                    Image(systemName: "xmark")
                }
                .blitzButton(.quiet)
                .controlSize(.mini)
                .accessibilityLabel("Dismiss")
            }
            HStack(spacing: 8) {
                Button(action: actions.openClips) {
                    Label("Open Clips", systemImage: BlitzSymbols.library)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.secondary)
                .controlSize(.small)

                Button(action: actions.saveLastClipToPhotos) {
                    Label("Save to Photos", systemImage: BlitzSymbols.saveToMac)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.accent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private func warningBanner(_ warning: String) -> some View {
        warningLine(warning)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private func infoBanner(_ message: String) -> some View {
        Text(message)
            .font(BlitzType.label)
            .foregroundStyle(BlitzUI.primaryText)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private var recordingControls: some View {
        VStack(spacing: 12) {
            if let warning = presentation.warning {
                warningBanner(warning)
            }
            if presentation.isStandaloneRecording || presentation.isMacConnected {
                HStack(spacing: 10) {
                    Button(action: actions.markMoment) {
                        Label(momentButtonTitle, systemImage: "bookmark")
                            .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.secondary)
                    .controlSize(.large)
                    Button(action: actions.togglePause) {
                        Label(
                            presentation.isPaused ? "Resume" : "Pause",
                            systemImage: presentation.isPaused ? "play.fill" : "pause.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .blitzButton(.secondary)
                    .controlSize(.large)
                }
            }
            Button(action: actions.stop) {
                Label("Stop recording", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(.record)
            .controlSize(.extraLarge)
        }
    }

    private var momentButtonTitle: String {
        if presentation.isStandaloneRecording, presentation.standaloneMomentCount > 0 {
            return "Mark (\(presentation.standaloneMomentCount))"
        }
        return "Mark moment"
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if case .failed = presentation.stage {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(BlitzUI.warning)
                        .accessibilityHidden(true)
                }
                Text(cardTitle)
                    .font(BlitzType.title)
                    .foregroundStyle(BlitzUI.primaryText)
                Spacer(minLength: 8)
                if case .sending(let fraction) = presentation.stage,
                   let fraction,
                   fraction < 0.995 {
                    Text(min(0.99, max(0, fraction)), format: .percent.precision(.fractionLength(0)))
                        .font(BlitzType.numeric)
                        .foregroundStyle(BlitzUI.secondaryText)
                }
            }
            switch presentation.stage {
            case .sending(let fraction):
                if let fraction, fraction >= 0.995 {
                    ProgressView()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ProgressView(value: min(0.99, max(0, fraction ?? 0)))
                        .tint(BlitzUI.accent)
                }
            case .preparing, .stopping:
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            default:
                EmptyView()
            }
            if let detail = cardDetail {
                Text(detail)
                    .font(BlitzType.body)
                    .foregroundStyle(BlitzUI.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = presentation.warning {
                warningLine(warning)
            }
            cardActions
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    @ViewBuilder
    private var cardActions: some View {
        switch presentation.stage {
        case .failed:
            HStack(spacing: 8) {
                Button("Record on Device", systemImage: "record.circle", action: actions.startRecording)
                    .blitzButton(.accent)
                Button("Connection Details", action: actions.showDetails)
                    .blitzButton(.secondary)
            }
        case .saved:
            Button("Open Clips", systemImage: BlitzSymbols.library, action: actions.openClips)
                .blitzButton(.secondary)
        default:
            EmptyView()
        }
    }

    private func warningLine(_ warning: String) -> some View {
        Label(warning, systemImage: "exclamationmark.triangle.fill")
            .font(BlitzType.label)
            .foregroundStyle(BlitzUI.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cardTitle: String {
        switch presentation.stage {
        case .ready: "Ready to record"
        case .preparing: "Getting ready"
        case .stopping: "Finishing the clip"
        case .sending(let fraction):
            (fraction ?? 0) >= 0.995 ? "Finishing on your Mac" : "Sending to your Mac"
        case .saved: "Saved on this device"
        case .failed: "Recording stopped"
        case .pairing, .recording: ""
        }
    }

    private var cardDetail: String? {
        switch presentation.stage {
        case .ready:
            presentation.captureFacts
        case .sending(let fraction):
            (fraction ?? 0) >= 0.995
                ? "Verifying and importing the clip."
                : "Keep BlitzRecorder open on both devices."
        case .saved:
            "Saved in Clips. Share, save to Photos, or let your Mac import it when connected."
        case .failed(let message):
            message
        default:
            presentation.captureFacts
        }
    }
}

private struct CompanionPairingCard: View {
    let pairing: CompanionCameraPresentation.Pairing
    let actions: CompanionCameraActions

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                BlitzAppIcon(image: Bundle.main.blitzRecorderMacIcon.map(Image.init(uiImage:)), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BlitzType.title)
                        .foregroundStyle(BlitzUI.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(BlitzType.body)
                        .foregroundStyle(BlitzUI.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            switch pairing.step {
            case .waitingForMac:
                HStack(spacing: 10) {
                    Button("Try again", systemImage: "arrow.clockwise", action: actions.findMac)
                        .blitzButton(.secondary)
                    Spacer(minLength: 8)
                    Button("Use Standalone", action: actions.declineMac)
                        .blitzButton(.quiet)
                }
            case .approval:
                Button(action: actions.approveMac) {
                    Label("Connect", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.accent)
                .controlSize(.extraLarge)
                HStack(spacing: 10) {
                    Button("Use a code instead", action: actions.useCode)
                        .blitzButton(.quiet)
                    Spacer(minLength: 0)
                    Button("Not now", action: actions.declineMac)
                        .blitzButton(.quiet)
                }
            case .updateNeeded(let macIsOlder):
                HStack(spacing: 10) {
                    Button("Try again", systemImage: "arrow.clockwise", action: actions.findMac)
                        .blitzButton(.secondary)
                    Spacer(minLength: 8)
                    if macIsOlder {
                        Link("Get the latest Mac app", destination: BlitzRecorderProductIdentity.macInstallURL)
                            .font(BlitzType.label)
                            .foregroundStyle(BlitzUI.accent)
                    }
                }
            case .code:
                VStack(alignment: .leading, spacing: 8) {
                    Text(pairing.code)
                        .font(BlitzType.largeTitle.monospacedDigit())
                        .tracking(6)
                        .foregroundStyle(BlitzUI.primaryText)
                        .textSelection(.enabled)
                        .accessibilityLabel("Pairing code \(pairing.code.map(String.init).joined(separator: " "))")
                    HStack {
                        Text("Type it on your Mac when asked.")
                            .font(BlitzType.body)
                            .foregroundStyle(BlitzUI.secondaryText)
                        Spacer()
                        Button("Close", action: actions.declineMac)
                            .blitzButton(.quiet)
                    }
                }
            }
        }
        .padding(20)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private var title: String {
        switch pairing.step {
        case .waitingForMac: "Pair with BlitzRecorder on Mac"
        case .approval: pairing.macName.map { "Connect to \($0)?" } ?? "Connect to your Mac?"
        case .code: "Enter this code on your Mac"
        case .updateNeeded(let macIsOlder): macIsOlder ? "Update BlitzRecorder on your Mac" : "Update this app"
        }
    }

    private var subtitle: String {
        switch pairing.step {
        case .waitingForMac: "Open BlitzRecorder on the same Wi‑Fi or USB‑C cable, or close to record standalone."
        case .approval: "BlitzRecorder wants to use this camera. It reconnects automatically next time."
        case .code: "Only needed once. After that, your Mac connects on its own."
        case .updateNeeded(let macIsOlder): macIsOlder
            ? "This app is newer than BlitzRecorder on your Mac. Update the Mac app, then try again."
            : "BlitzRecorder on your Mac is newer than this app. Update BlitzRecorder Camera from the App Store."
        }
    }
}

private struct CompanionMicMeterPill: View {
    let level: Double
    let isMuted: Bool
    let isClipping: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isMuted ? "mic.slash" : "mic")
                .font(BlitzType.captionEmphasis)
                .foregroundStyle(isMuted ? BlitzUI.warning : (isClipping ? BlitzUI.recordRed : BlitzUI.primaryText))
            if isMuted {
                Text("Muted")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.warning)
            } else {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(BlitzUI.primaryText.opacity(0.18))
                        Capsule()
                            .fill(isClipping ? BlitzUI.recordRed : (level > 0.78 ? BlitzUI.warning : BlitzUI.accent))
                            .frame(width: max(4, proxy.size.width * min(1, max(0, level))))
                    }
                }
                .frame(width: 34, height: 6)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: BlitzControlMetrics.height(.regular))
        .blitzGlass(cornerRadius: BlitzUI.cardRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isMuted ? "Mac microphone muted" : (isClipping ? "Mac microphone clipping" : "Mac microphone level"))
    }
}

private struct CompanionTeleprompterCard: View {
    struct Configuration {
        let text: String
        let size: RemoteCameraTeleprompterSize
        let isScrolling: Bool
        let pointsPerSecond: Double
        let resetToken: Int
        let isMacManaged: Bool
        let onToggleScroll: () -> Void
        let onReset: () -> Void
        let onEdit: () -> Void
    }

    let configuration: Configuration
    @State private var isCollapsed = false
    @State private var scrollOffset: CGFloat = 0
    @State private var textHeight: CGFloat = 0

    private var textFont: Font {
        switch configuration.size {
        case .compact: return BlitzType.caption
        case .regular: return BlitzType.callout
        case .large: return BlitzType.title
        }
    }

    private var maxCardHeight: CGFloat {
        switch configuration.size {
        case .compact: return 104
        case .regular: return 138
        case .large: return 172
        }
    }

    private var maxScrollOffset: CGFloat {
        max(0, textHeight - maxCardHeight + 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    configuration.isMacManaged ? "Studio Teleprompter" : "Teleprompter",
                    systemImage: "text.alignleft"
                )
                .font(BlitzType.captionEmphasis)
                .foregroundStyle(BlitzUI.secondaryText)
                Spacer(minLength: 6)
                if !configuration.isMacManaged, !isCollapsed {
                    Button(action: configuration.onToggleScroll) {
                        Image(systemName: configuration.isScrolling ? "pause.fill" : "play.fill")
                    }
                    .blitzButton(.quiet)
                    .controlSize(.mini)
                    .accessibilityLabel(configuration.isScrolling ? "Pause teleprompter scroll" : "Start teleprompter scroll")

                    Button(action: {
                        scrollOffset = 0
                        configuration.onReset()
                    }) {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .blitzButton(.quiet)
                    .controlSize(.mini)
                    .accessibilityLabel("Reset teleprompter to top")

                    Button(action: configuration.onEdit) {
                        Image(systemName: BlitzSymbols.rename)
                    }
                    .blitzButton(.quiet)
                    .controlSize(.mini)
                    .accessibilityLabel("Edit teleprompter script")
                }
                Button {
                    isCollapsed.toggle()
                } label: {
                    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                }
                .blitzButton(.quiet)
                .controlSize(.mini)
                .accessibilityLabel(isCollapsed ? "Show teleprompter" : "Hide teleprompter")
            }
            if !isCollapsed {
                if configuration.isMacManaged {
                    Text(configuration.text)
                        .font(textFont)
                        .foregroundStyle(BlitzUI.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(configuration.text)
                            .font(textFont)
                            .foregroundStyle(BlitzUI.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { newHeight in
                                textHeight = newHeight
                            }
                            .offset(y: -min(scrollOffset, maxScrollOffset))
                    }
                    .frame(height: textHeight > 0 ? min(textHeight + 4, maxCardHeight) : nil)
                    .frame(maxHeight: maxCardHeight)
                    .clipped()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
        .onChange(of: configuration.resetToken) { _, _ in
            scrollOffset = 0
        }
        .task(id: configuration.isScrolling) {
            guard configuration.isScrolling else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { break }
                if maxScrollOffset > 0 {
                    scrollOffset = min(maxScrollOffset, scrollOffset + CGFloat(configuration.pointsPerSecond * 0.05))
                }
            }
        }
    }
}

struct CompanionSceneCropGuide: View {
    let cropRect: RemoteCameraNormalizedRect

    var body: some View {
        GeometryReader { proxy in
            let rect = CGRect(
                x: proxy.size.width * min(1, max(0, cropRect.x)),
                y: proxy.size.height * min(1, max(0, cropRect.y)),
                width: proxy.size.width * min(1, max(0.05, cropRect.width)),
                height: proxy.size.height * min(1, max(0.05, cropRect.height))
            )
            ZStack {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: proxy.size))
                    path.addRect(rect)
                }
                .fill(BlitzUI.canvasBackground.opacity(0.42), style: FillStyle(eoFill: true))
                Rectangle()
                    .strokeBorder(BlitzUI.primaryText.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }
}

#Preview("Standalone Ready") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: false,
        isStandaloneRecording: false,
        isStandalonePaused: false,
        standaloneMomentCount: 0,
        cameraAuthorizationDenied: false,
        stage: .ready,
        macName: nil,
        captureFacts: "Wide · 4K · 60 fps",
        warning: nil,
        statusBanner: nil,
        waitingClipCount: 3,
        lastSavedClip: nil,
        availableLenses: [.ultraWide, .wide, .telephoto, .frontWide],
        selectedLens: .wide,
        framingGuide: .vertical9x16,
        supportsTorch: true,
        isTorchOn: false,
        teleprompter: .init(isEnabled: true, scriptText: StandaloneTeleprompterSettings.sampleScript),
        isTeleprompterScrolling: false,
        teleprompterResetToken: 0,
        studioHUD: nil
    ))
}

private struct CompanionCameraPreviewHost: View {
    let presentation: CompanionCameraPresentation

    var body: some View {
        CompanionCameraOverlay(presentation: presentation, actions: .init(
            startRecording: {}, stop: {}, togglePause: {}, markMoment: {},
            selectLens: { _ in }, flipLens: {}, toggleTorch: {},
            openTeleprompter: {}, toggleTeleprompterScroll: {}, resetTeleprompterScroll: {},
            openCameraControls: {}, openClips: {}, saveLastClipToPhotos: {},
            dismissLastClipBanner: {}, openSystemSettings: {},
            approveMac: {}, useCode: {}, declineMac: {}, findMac: {}, showDetails: {}
        ))
        .background {
            LinearGradient(colors: [.indigo, .teal, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
    }
}
