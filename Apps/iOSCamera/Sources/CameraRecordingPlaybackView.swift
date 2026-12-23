import AVFoundation
import BlitzRecorderDesign
import SwiftUI
import UIKit

struct CameraRecordingPlaybackView: View {
    let recording: CameraPendingRecording
    let retryImport: () -> Void
    let delete: () -> Void
    var onClipsMutated: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @AppStorage("blitzreels.playbackCardDismissed") private var isBlitzReelsCardDismissed = false
    @State private var playback: CameraRecordingPlaybackModel
    @State private var zoomResetToken = 0
    @State private var showsTrimSheet = false
    @State private var isSavingToPhotos = false
    @State private var isOpeningBlitzReels = false
    @State private var hasSavedToPhotos = false
    @State private var actionBanner: String?
    @State private var actionError: String?

    init(
        recording: CameraPendingRecording,
        retryImport: @escaping () -> Void,
        delete: @escaping () -> Void,
        onClipsMutated: @escaping (String) -> Void = { _ in }
    ) {
        self.recording = recording
        self.retryImport = retryImport
        self.delete = delete
        self.onClipsMutated = onClipsMutated
        _playback = State(initialValue: CameraRecordingPlaybackModel(url: recording.url))
    }

    var body: some View {
        ZStack {
            BlitzUI.projectLibraryBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ZoomablePlayerSurface(player: playback.player, resetToken: zoomResetToken)
                        .frame(maxWidth: .infinity)
                        .aspectRatio(playback.displayAspectRatio, contentMode: .fit)
                        .background(BlitzUI.canvasBackground)
                        .clipShape(RoundedRectangle(cornerRadius: BlitzUI.surfaceRadius, style: .continuous))
                        .accessibilityLabel("Recording preview")

                    if let actionBanner {
                        Label(actionBanner, systemImage: "checkmark.circle.fill")
                            .font(BlitzType.label)
                            .foregroundStyle(BlitzUI.accent)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { BlitzSelectedBackground(cornerRadius: BlitzUI.cardRadius) }
                    }
                    if let actionError {
                        Label(actionError, systemImage: "exclamationmark.triangle")
                            .font(BlitzType.label)
                            .foregroundStyle(BlitzUI.warning)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background { BlitzSelectedBackground(cornerRadius: BlitzUI.cardRadius) }
                    }

                    playbackControls

                    clipActionsCard

                    if !isBlitzReelsCardDismissed {
                        BlitzReelsPlaybackHandoffCard(configuration: .init(
                            durationSeconds: playback.durationSeconds,
                            isBusy: isOpeningBlitzReels,
                            onOpen: {
                                playback.pause()
                                Task { await handoffToBlitzReels() }
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isBlitzReelsCardDismissed = true
                                }
                            }
                        ))
                    }

                    if !recording.markedMomentsSeconds.isEmpty {
                        markedMomentsSection
                    }

                    metadata
                }
                .padding()
            }
        }
        .navigationTitle("Clip")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: recording.url) {
                    Label("Share", systemImage: BlitzSymbols.export)
                }

                if recording.canSendToMac {
                    Button("Send to Mac", systemImage: "arrow.clockwise") {
                        retryImport()
                    }
                }

                Button("Delete", systemImage: BlitzSymbols.delete, role: .destructive) {
                    playback.pause()
                    delete()
                    dismiss()
                }
            }
        }
        .sheet(isPresented: $showsTrimSheet) {
            CameraClipTrimSheet(configuration: .init(
                recording: recording,
                durationSeconds: playback.durationSeconds,
                onFinished: { message in
                    playback.reload()
                    actionBanner = message
                    onClipsMutated(message)
                }
            ))
        }
        .onAppear {
            playback.start()
        }
        .onDisappear {
            playback.pause()
        }
        .tint(BlitzUI.accent)
    }

    private var clipActionsCard: some View {
        VStack(spacing: 10) {
            Button {
                Task { await saveToPhotos() }
            } label: {
                Label(isSavingToPhotos ? "Saving..." : "Save to Photos", systemImage: BlitzSymbols.saveToMac)
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(.accent)
            .controlSize(.large)
            .disabled(isSavingToPhotos)

            HStack(spacing: 10) {
                ShareLink(item: recording.url) {
                    Label("Share", systemImage: BlitzSymbols.export)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.secondary)
                .controlSize(.large)

                Button {
                    playback.pause()
                    showsTrimSheet = true
                } label: {
                    Label("Trim", systemImage: BlitzSymbols.edit)
                        .frame(maxWidth: .infinity)
                }
                .blitzButton(.secondary)
                .controlSize(.large)
                .disabled(!playback.canSeek || playback.durationSeconds < 0.6)
            }
        }
        .padding()
        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
    }

    private var markedMomentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BlitzUI.sectionLabel("Marked Moments")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(recording.markedMomentsSeconds.enumerated()), id: \.offset) { index, seconds in
                        Button {
                            playback.jump(to: seconds)
                        } label: {
                            Label(
                                "#\(index + 1)  \(CameraRecordingPlaybackModel.timeLabel(for: seconds))",
                                systemImage: "bookmark"
                            )
                        }
                        .blitzButton(.secondary)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding()
        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
    }

    private func saveToPhotos() async {
        isSavingToPhotos = true
        actionError = nil
        actionBanner = nil
        defer { isSavingToPhotos = false }
        do {
            try await CameraPhotoLibraryExporter.saveVideoToPhotos(at: recording.url)
            hasSavedToPhotos = true
            actionBanner = "Saved to your Photo Library"
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func handoffToBlitzReels() async {
        isOpeningBlitzReels = true
        actionError = nil
        defer { isOpeningBlitzReels = false }
        let outcome = await BlitzReelsCompanionHandoff.perform(.init(
            clipURL: recording.url,
            alreadySavedToPhotos: hasSavedToPhotos
        ))
        switch outcome {
        case .openedInstalledApp(let saved), .presentedAppStore(let saved):
            if saved {
                hasSavedToPhotos = true
                actionBanner = "Saved to Photos for BlitzReels"
            }
        }
    }

    private var playbackControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                Button {
                    playback.togglePlayback()
                } label: {
                    Label(
                        playback.isPlaying ? "Pause" : "Play",
                        systemImage: playback.isPlaying ? "pause.fill" : "play.fill"
                    )
                    .labelStyle(.iconOnly)
                    .frame(width: 22)
                }
                .blitzButton(.accent)

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { playback.currentSeconds },
                            set: { playback.scrub(to: $0) }
                        ),
                        in: 0...playback.seekableDuration,
                        onEditingChanged: playback.setScrubbing
                    )
                    .disabled(!playback.canSeek)

                    HStack {
                        Text(playback.currentTimeLabel)
                        Spacer()
                        Text(playback.durationLabel)
                    }
                    .font(BlitzType.numeric)
                    .foregroundStyle(BlitzUI.secondaryText)
                }
            }

            Button {
                zoomResetToken += 1
            } label: {
                Label("Reset view", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .blitzButton(.secondary)

            if let message = playback.statusMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(BlitzType.caption)
                    .foregroundStyle(BlitzUI.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Created", value: recording.createdAtLabel)
            LabeledContent("Source", value: recording.isStandalone ? "Recorded on this device" : "Paired Mac take")
            LabeledContent("Size", value: recording.byteCountLabel)
            LabeledContent("Resolution", value: playback.resolutionLabel)
            LabeledContent("Codec", value: playback.codecLabel)
            LabeledContent("Frame rate", value: playback.frameRateLabel)
        }
        .font(BlitzType.body)
        .foregroundStyle(BlitzUI.primaryText)
        .padding()
        .background { BlitzSelectedBackground(cornerRadius: BlitzUI.surfaceRadius) }
    }
}

@MainActor
@Observable
private final class CameraRecordingPlaybackModel {
    private let url: URL
    let player: AVPlayer

    var currentSeconds = 0.0
    var durationSeconds = 0.0
    var isPlaying = false
    var statusMessage: String?
    var displayAspectRatio = 9.0 / 16.0
    var resolutionLabel = "Loading"
    var codecLabel = "Loading"
    var frameRateLabel = "Loading"

    private var isScrubbing = false
    private var didLoadDuration = false
    private var timeObserver: Any?
    private var metadataTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?

    init(url: URL) {
        self.url = url
        player = AVPlayer(url: url)
        loadMetadata(from: url)
    }

    deinit {
        MainActor.assumeIsolated {
            tearDown()
        }
    }

    var canSeek: Bool {
        durationSeconds.isFinite && durationSeconds > 0
    }

    var seekableDuration: Double {
        max(durationSeconds, 0.1)
    }

    var currentTimeLabel: String {
        Self.timeLabel(for: currentSeconds)
    }

    var durationLabel: String {
        canSeek ? Self.timeLabel(for: durationSeconds) : "--:--"
    }

    func start() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                self?.updateCurrentTime(time)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.didFinishPlayback()
            }
        }
    }

    func reload() {
        tearDown()
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        currentSeconds = 0
        loadMetadata(from: url)
        start()
    }

    func jump(to seconds: Double) {
        currentSeconds = clamped(seconds)
        seek(to: currentSeconds)
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            if canSeek, currentSeconds >= durationSeconds {
                seek(to: 0)
            }
            statusMessage = nil
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func tearDown() {
        pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        metadataTask?.cancel()
        metadataTask = nil
    }

    func scrub(to seconds: Double) {
        currentSeconds = clamped(seconds)
    }

    func setScrubbing(_ isEditing: Bool) {
        isScrubbing = isEditing
        guard !isEditing else { return }
        seek(to: currentSeconds)
    }

    private func loadMetadata(from url: URL) {
        metadataTask?.cancel()
        metadataTask = Task {
            let asset = AVURLAsset(url: url)
            do {
                let duration = try await asset.load(.duration)
                guard !Task.isCancelled else { return }
                let seconds = duration.seconds
                durationSeconds = seconds.isFinite ? max(seconds, 0) : 0
                didLoadDuration = true
                statusMessage = durationSeconds > 0 ? nil : "Length not available"

                guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                    resolutionLabel = "No video track"
                    codecLabel = "Unknown"
                    frameRateLabel = "Unknown"
                    return
                }

                let naturalSize = try await videoTrack.load(.naturalSize)
                let preferredTransform = try await videoTrack.load(.preferredTransform)
                let orientedRect = CGRect(origin: .zero, size: naturalSize)
                    .applying(preferredTransform)
                    .standardized
                let width = abs(orientedRect.width)
                let height = abs(orientedRect.height)
                if width > 0, height > 0 {
                    displayAspectRatio = Double(width / height)
                    resolutionLabel = "\(Int(width.rounded()))x\(Int(height.rounded()))"
                } else {
                    resolutionLabel = "Unknown"
                }

                let frameRate = try await videoTrack.load(.nominalFrameRate)
                frameRateLabel = frameRate > 0
                    ? "\(Self.trimmed(frameRate)) fps"
                    : "Variable/unknown"

                let formatDescriptions = try await videoTrack.load(.formatDescriptions)
                codecLabel = Self.codecLabel(for: formatDescriptions.first)
            } catch {
                guard !Task.isCancelled else { return }
                didLoadDuration = true
                statusMessage = "Couldn’t read clip length"
                resolutionLabel = "Unknown"
                codecLabel = "Unknown"
                frameRateLabel = "Unknown"
            }
        }
    }

    private func updateCurrentTime(_ time: CMTime) {
        if !didLoadDuration, let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite {
            durationSeconds = max(itemDuration, 0)
        }
        guard !isScrubbing else { return }
        currentSeconds = clamped(time.seconds)
        isPlaying = player.timeControlStatus == .playing
    }

    private func didFinishPlayback() {
        currentSeconds = durationSeconds
        isPlaying = false
    }

    private func seek(to seconds: Double) {
        let time = CMTime(seconds: clamped(seconds), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        if canSeek {
            return min(max(seconds, 0), durationSeconds)
        }
        return max(seconds, 0)
    }

    static func timeLabel(for seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let totalSeconds = max(Int(seconds.rounded()), 0)
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }

    private static func codecLabel(for formatDescription: CMFormatDescription?) -> String {
        guard let formatDescription else { return "Unknown" }
        let codec = CMFormatDescriptionGetMediaSubType(formatDescription)
        switch codec {
        case kCMVideoCodecType_HEVC:
            return "HEVC"
        case kCMVideoCodecType_H264:
            return "H.264"
        case kCMVideoCodecType_AppleProRes422:
            return "ProRes 422"
        case kCMVideoCodecType_AppleProRes4444:
            return "ProRes 4444"
        default:
            return fourCharacterCode(codec)
        }
    }

    private static func fourCharacterCode(_ value: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
        return String(bytes: bytes, encoding: .macOSRoman) ?? "\(value)"
    }

    private static func trimmed(_ value: Float) -> String {
        if value.rounded() == value {
            return "\(Int(value))"
        }
        return String(format: "%.2f", value)
    }
}

private struct ZoomablePlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let resetToken: Int

    func makeUIView(context: Context) -> ZoomablePlayerScrollView {
        let view = ZoomablePlayerScrollView()
        view.configure(player: player, resetToken: resetToken)
        return view
    }

    func updateUIView(_ view: ZoomablePlayerScrollView, context: Context) {
        view.configure(player: player, resetToken: resetToken)
    }
}

private final class ZoomablePlayerScrollView: UIScrollView, UIScrollViewDelegate {
    private let playerView = PlayerLayerView()
    private var currentResetToken = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        delaysContentTouches = false
        playerView.backgroundColor = .black
        addSubview(playerView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == minimumZoomScale {
            playerView.frame = bounds
            contentSize = bounds.size
        }
        centerContent()
    }

    func configure(player: AVPlayer, resetToken: Int) {
        playerView.player = player
        if playerView.frame == .zero {
            playerView.frame = bounds
            contentSize = bounds.size
        }
        guard resetToken != currentResetToken else { return }
        currentResetToken = resetToken
        setZoomScale(minimumZoomScale, animated: true)
        playerView.frame = bounds
        contentSize = bounds.size
        centerContent()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        playerView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
    }

    private func centerContent() {
        let horizontalInset = max(0, (bounds.width - contentSize.width) / 2)
        let verticalInset = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(
            top: verticalInset,
            left: horizontalInset,
            bottom: verticalInset,
            right: horizontalInset
        )
    }
}

private final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    private var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
