import BlitzRecorderCore
import BlitzRecorderDesign
import SwiftUI

/// Everything the camera tab shows, derived once from the store so each state can be previewed.
struct CompanionCameraPresentation: Equatable {
    struct Pairing: Equatable {
        let code: String
        let connection: RemoteCameraConnectionState
        let step: CompanionPairingStep
        /// The Mac asking to connect, once it has said hello. Older Mac apps do not send a name.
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
    let stage: Stage
    let macName: String?
    let captureFacts: String?
    let warning: String?
    let waitingClipCount: Int
    let studioHUD: RemoteCameraStudioHUD?

    init(
        isMacConnected: Bool,
        stage: Stage,
        macName: String?,
        captureFacts: String?,
        warning: String?,
        waitingClipCount: Int,
        studioHUD: RemoteCameraStudioHUD? = nil
    ) {
        self.isMacConnected = isMacConnected
        self.stage = stage
        self.macName = macName
        self.captureFacts = captureFacts
        self.warning = warning
        self.waitingClipCount = waitingClipCount
        self.studioHUD = studioHUD
    }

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
        isRecording && studioHUD?.isPaused == true
    }
}

struct CompanionCameraActions {
    let approveMac: () -> Void
    let useCode: () -> Void
    let declineMac: () -> Void
    let findMac: () -> Void
    let showDetails: () -> Void
    let stop: () -> Void
    let openClips: () -> Void
    let markMoment: () -> Void
    let togglePause: () -> Void

    init(
        approveMac: @escaping () -> Void,
        useCode: @escaping () -> Void,
        declineMac: @escaping () -> Void,
        findMac: @escaping () -> Void,
        showDetails: @escaping () -> Void,
        stop: @escaping () -> Void,
        openClips: @escaping () -> Void,
        markMoment: @escaping () -> Void = {},
        togglePause: @escaping () -> Void = {}
    ) {
        self.approveMac = approveMac
        self.useCode = useCode
        self.declineMac = declineMac
        self.findMac = findMac
        self.showDetails = showDetails
        self.stop = stop
        self.openClips = openClips
        self.markMoment = markMoment
        self.togglePause = togglePause
    }
}

struct CompanionCameraOverlay: View {
    let presentation: CompanionCameraPresentation
    let actions: CompanionCameraActions
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            if let cropRect = presentation.studioHUD?.cropRect, !presentation.isPairing {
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
                HStack(spacing: 10) {
                    if !presentation.isPairing {
                        statusBar
                    }
                    if let hud = presentation.studioHUD, !presentation.isPairing {
                        CompanionMicMeterPill(
                            level: hud.micLevel,
                            isMuted: hud.isMicMuted,
                            isClipping: hud.isMicClipping
                        )
                    }
                    Spacer(minLength: 8)
                    Button(action: actions.showDetails) {
                        Image(systemName: "info.circle")
                    }
                    .blitzButton(.secondary)
                    .accessibilityLabel("Connection details")
                }
                if let hud = presentation.studioHUD,
                   let prompt = hud.teleprompterText,
                   !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !presentation.isPairing {
                    CompanionTeleprompterCard(
                        text: prompt,
                        size: hud.teleprompterSize ?? .regular
                    )
                    .frame(maxWidth: 460)
                }
                Spacer(minLength: 16)
                bottomContent
                    .frame(maxWidth: 460)
                    .frame(maxWidth: .infinity, alignment: isLandscape ? .trailing : .center)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .animation(.easeOut(duration: 0.15), value: presentation)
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
                    CompanionStatusLabel(text: presentation.macName ?? "Connected", tone: .live)
                } else {
                    CompanionStatusLabel(text: "Mac not connected", tone: .warning)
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
        default:
            statusCard
        }
    }

    private var recordingControls: some View {
        VStack(spacing: 12) {
            if let warning = presentation.warning {
                warningLine(warning)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
            }
            if presentation.isMacConnected {
                HStack(spacing: 10) {
                    Button(action: actions.markMoment) {
                        Label("Mark moment", systemImage: "bookmark")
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
            Button("See details", action: actions.showDetails)
                .blitzButton(.secondary)
        case .saved:
            Button("Open Clips", systemImage: BlitzSymbols.library, action: actions.openClips)
                .blitzButton(.secondary)
        case .ready where presentation.waitingClipCount > 0:
            Button(Self.waitingTitle(presentation.waitingClipCount), systemImage: BlitzSymbols.library,
                   action: actions.openClips)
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
        case .saved: "Saved on this iPhone"
        case .failed: "Recording stopped"
        case .pairing, .recording: ""
        }
    }

    private var cardDetail: String? {
        switch presentation.stage {
        case .ready:
            presentation.captureFacts ?? "Your Mac starts and stops each take."
        case .sending(let fraction):
            (fraction ?? 0) >= 0.995
                ? "Verifying and importing the clip."
                : "Keep BlitzRecorder open on both devices."
        case .saved:
            "Your Mac imports it the next time it connects."
        case .failed(let message):
            message
        default:
            presentation.captureFacts
        }
    }

    static func waitingTitle(_ count: Int) -> String {
        count == 1 ? "1 clip waiting to send" : "\(count) clips waiting to send"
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
                    if Self.needsRetry(pairing.connection) {
                        Button("Try again", systemImage: "arrow.clockwise", action: actions.findMac)
                            .blitzButton(.secondary)
                    }
                    Spacer(minLength: 8)
                    Link("No Mac app yet?", destination: BlitzRecorderProductIdentity.macInstallURL)
                        .font(BlitzType.label)
                        .foregroundStyle(BlitzUI.accent)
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(pairing.code)
                        .font(BlitzType.largeTitle.monospacedDigit())
                        .tracking(6)
                        .foregroundStyle(BlitzUI.primaryText)
                        .textSelection(.enabled)
                        .accessibilityLabel("Pairing code \(pairing.code.map(String.init).joined(separator: " "))")
                    Text("Type it on your Mac when it asks.")
                        .font(BlitzType.body)
                        .foregroundStyle(BlitzUI.secondaryText)
                }
            }
        }
        .padding(20)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }

    private var title: String {
        switch pairing.step {
        case .waitingForMac: "Open BlitzRecorder on your Mac"
        case .approval: pairing.macName.map { "Connect to \($0)?" } ?? "Connect to your Mac?"
        case .code: "Enter this code on your Mac"
        case .updateNeeded(let macIsOlder): macIsOlder ? "Update BlitzRecorder on your Mac" : "Update this app"
        }
    }

    private var subtitle: String {
        switch pairing.step {
        case .waitingForMac: Self.needsRetry(pairing.connection)
            ? "Can’t reach your Mac. Check that both are on the same Wi‑Fi, then try again."
            : "Choose this iPhone as the camera. Same Wi‑Fi on both."
        case .approval: "BlitzRecorder on this Mac wants to use your iPhone as its camera. It is remembered for next time."
        case .code: "Only needed once. After that, your Mac connects on its own."
        case .updateNeeded(let macIsOlder): macIsOlder
            ? "This iPhone app is newer than BlitzRecorder on your Mac. Update the Mac app, then try again."
            : "BlitzRecorder on your Mac is newer than this app. Update BlitzRecorder Camera from the App Store."
        }
    }

    private static func needsRetry(_ connection: RemoteCameraConnectionState) -> Bool {
        switch connection {
        case .degraded, .disconnected, .unavailable: true
        case .discovering, .pairing, .connected: false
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
                .frame(width: 54, height: 6)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: BlitzControlMetrics.height(.regular))
        .blitzGlass(cornerRadius: BlitzUI.cardRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isMuted ? "Mac microphone muted" : (isClipping ? "Mac microphone clipping" : "Mac microphone level"))
    }
}

private struct CompanionTeleprompterCard: View {
    let text: String
    let size: RemoteCameraTeleprompterSize
    @State private var isCollapsed = false

    private var textFont: Font {
        switch size {
        case .compact: return BlitzType.caption
        case .regular: return BlitzType.body
        case .large: return BlitzType.title
        }
    }

    private var maxCardHeight: CGFloat {
        switch size {
        case .compact: return 96
        case .regular: return 124
        case .large: return 156
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Teleprompter", systemImage: "text.alignleft")
                    .font(BlitzType.captionEmphasis)
                    .foregroundStyle(BlitzUI.secondaryText)
                Spacer(minLength: 8)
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
                ScrollView(.vertical, showsIndicators: true) {
                    Text(text)
                        .font(textFont)
                        .foregroundStyle(BlitzUI.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxHeight: maxCardHeight)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .blitzGlass(cornerRadius: BlitzUI.surfaceRadius)
    }
}

private struct CompanionSceneCropGuide: View {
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

#Preview("Pairing") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .pairing(.init(code: "482913", connection: .pairing, step: .approval, macName: "Virgile’s MacBook Pro")), macName: nil,
        captureFacts: nil, warning: nil, waitingClipCount: 0
    ))
}

#Preview("Waiting") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .pairing(.init(code: "482913", connection: .discovering, step: .waitingForMac, macName: nil)), macName: nil,
        captureFacts: nil, warning: nil, waitingClipCount: 0
    ))
}

#Preview("Ready") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .ready, macName: "Virgile’s MacBook Pro",
        captureFacts: "Wide · 4K · 30 fps", warning: nil, waitingClipCount: 2
    ))
}

#Preview("Recording") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .recording(elapsed: "12:31"), macName: "Virgile’s MacBook Pro",
        captureFacts: "Wide · 4K · 30 fps", warning: "iPhone camera lens looks smudged; wipe it clean", waitingClipCount: 0
    ))
}

#Preview("Sending") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .sending(fraction: 0.42), macName: "Virgile’s MacBook Pro",
        captureFacts: nil, warning: nil, waitingClipCount: 0
    ))
}

#Preview("Failed") {
    CompanionCameraPreviewHost(presentation: .init(
        isMacConnected: true, stage: .failed(message: "The Mac disconnected during the take. The clip is saved on this iPhone."),
        macName: "Virgile’s MacBook Pro", captureFacts: nil, warning: nil, waitingClipCount: 0
    ))
}

private struct CompanionCameraPreviewHost: View {
    let presentation: CompanionCameraPresentation

    var body: some View {
        CompanionCameraOverlay(presentation: presentation, actions: .init(
            approveMac: {}, useCode: {}, declineMac: {}, findMac: {}, showDetails: {}, stop: {}, openClips: {}
        ))
        .background {
            LinearGradient(colors: [.indigo, .brown, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
    }
}
