import Foundation
import CoreMedia
import ScreenCaptureKit

enum TakeRecordingStopOutcome {
    case liveComposited(MediaWriterCompletion, warning: String?)
    case sourceFiles(CaptureSourceRunSummary)
    case none
}

struct ActiveCaptureFailure {
    let source: CaptureSource
    let error: Error
}

/// The window or display a ScreenCaptureKit stream showed went away (it was closed or unplugged).
/// The stream ends but the take does not: the coordinator moves the screen to another source.
struct ScreenSourceLost: Error {
    static func matches(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.noCaptureSource.rawValue
    }
}

struct PendingRecordingSceneEvent {
    let time: TimeInterval
    let scene: RecordingScene
    let transition: RecordingSceneTransition

    func resolving(scene: RecordingScene) -> PendingRecordingSceneEvent {
        PendingRecordingSceneEvent(time: time, scene: scene, transition: transition)
    }
}

@MainActor
protocol LiveCompositedRecording: AnyObject {
    var onCameraPreviewSampleBuffer: ((CMSampleBuffer, Int, Int) -> Void)? { get set }
    var onScreenPreviewFrame: ScreenPreviewer.FrameHandler? { get set }
    var activeScreenCaptureStream: SCStream? { get }

    func start(
        take: RecordingTake,
        settings: RecordingSettings,
        filter pickedFilter: SCContentFilter?,
        prerollSeconds: Int,
        prerollHandler: (@MainActor (Int) -> Void)?
    ) async throws
    func pause()
    func resume()
    func stop() async throws -> MediaWriterCompletion
    func updateScene(_ scene: RecordingScene, transition: RecordingSceneTransition)
    func updateScreenCapture(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws
    func switchMicrophone(to deviceID: String) async throws
    func setCaptureFailureHandler(_ handler: @escaping @MainActor (ActiveCaptureFailure) -> Void)
}

extension LiveCompositedRecording {
    var activeScreenCaptureStream: SCStream? { nil }
    func switchMicrophone(to deviceID: String) async throws {
        throw RecorderError.microphoneUnavailable
    }
    func setCaptureFailureHandler(_ handler: @escaping @MainActor (ActiveCaptureFailure) -> Void) {}
}

@MainActor
final class TakeRecordingRuntime {
    private enum Mode {
        case idle
        case liveCompositor
        case captureRun(CaptureSourceRun)
    }

    private let liveCompositedRecorder: LiveCompositedRecording
    var onStopProgress: ((CaptureStopProgress) -> Void)?

    private let cursorTracker = RecordingCursorTracker()
    var chromeTrack: ChromePrivacy? { cursorTracker.chromeTrack }
    private var mode: Mode = .idle
    private var cameraAngleRun = CameraAngleRun.none
    private var microphoneTrackRun = MicrophoneTrackRun.none
    private(set) var sceneEvents: [RecordingSceneEvent] = [] {
        didSet { recoveryJournal?.recordScenes(sceneEvents) }
    }
    private var recoveryJournal: TakeRecoveryJournal?
    private var timelineSegmentStartedAt: Date?
    private var timelineAccumulatedSeconds: TimeInterval = 0

    init(liveCompositedRecorder: LiveCompositedRecording = LiveCompositedRecorder()) {
        self.liveCompositedRecorder = liveCompositedRecorder
    }

    var isUsingLiveCompositor: Bool {
        if case .liveCompositor = mode { return true }
        return false
    }

    var activeScreenCaptureStream: SCStream? {
        switch mode {
        case .liveCompositor:
            liveCompositedRecorder.activeScreenCaptureStream
        case .captureRun(let captureRun):
            captureRun.activeScreenCaptureStream
        case .idle:
            nil
        }
    }

    func setLiveCompositorCameraPreviewHandler(_ handler: @escaping (CMSampleBuffer, Int, Int) -> Void) {
        liveCompositedRecorder.onCameraPreviewSampleBuffer = handler
    }

    func setLiveCompositorScreenPreviewHandler(_ handler: @escaping ScreenPreviewer.FrameHandler) {
        liveCompositedRecorder.onScreenPreviewFrame = handler
    }

    func setCaptureFailureHandler(_ handler: @escaping @MainActor (ActiveCaptureFailure) -> Void) {
        liveCompositedRecorder.setCaptureFailureHandler(handler)
    }

    @discardableResult
    func startLiveCompositedTake(
        take: RecordingTake,
        settings: RecordingSettings,
        initialScene: RecordingScene,
        pickedScreenFilter: SCContentFilter?,
        prerollSeconds: Int,
        prerollHandler: ((Int) -> Void)?
    ) async throws -> UInt64 {
        mode = .liveCompositor
        do {
            try await liveCompositedRecorder.start(
                take: take,
                settings: settings,
                filter: pickedScreenFilter,
                prerollSeconds: prerollSeconds,
                prerollHandler: prerollHandler
            )
        } catch {
            _ = try? await liveCompositedRecorder.stop()
            mode = .idle
            throw error
        }
        startSceneTimeline(scene: initialScene)
        return DispatchTime.now().uptimeNanoseconds
    }

    @discardableResult
    func startSourceFileTake(
        take: RecordingTake,
        settings: RecordingSettings,
        sceneTimelineSettings: RecordingSettings? = nil,
        initialScene: RecordingScene,
        pickedScreenFilter: SCContentFilter?,
        prerollSeconds: Int,
        screenRecorder: ScreenCaptureRecording,
        cameraRecorder: CameraCaptureRecording,
        remoteCameraRecorder: RemoteCameraCaptureRecording? = nil,
        audioRecorder: MicrophoneCaptureRecording,
        systemAudioRecorder: SystemAudioCaptureRecording,
        cameraAngles: CameraAngleRun,
        microphoneTracks: MicrophoneTrackRun,
        prerollHandler: ((Int) -> Void)?
    ) async throws -> CaptureSourceRunStartResult {
        let captureRunSettings = remoteCameraRecorder == nil
            ? settings
            : (sceneTimelineSettings ?? settings)
        let captureRun = CaptureSourceRun(
            take: take,
            settings: captureRunSettings,
            pickedScreenFilter: pickedScreenFilter,
            screenRecorder: screenRecorder,
            cameraRecorder: cameraRecorder,
            remoteCameraRecorder: remoteCameraRecorder,
            audioRecorder: audioRecorder,
            systemAudioRecorder: systemAudioRecorder
        )
        mode = .captureRun(captureRun)
        do {
            recoveryJournal = try TakeRecoveryJournal(take: take)
        } catch {
            NSLog("Recovery journal could not be created: %@", error.localizedDescription)
        }
        let start = try await captureRun.start(
            prerollSeconds: prerollSeconds,
            prerollHandler: prerollHandler
        )
        recoveryJournal?.recordTiming(timelineTrimOffsetSeconds: captureRun.timelineTrimOffset.seconds)
        cameraAngleRun = cameraAngles
        microphoneTrackRun = microphoneTracks
        async let anglesStarted: Void = cameraAngles.start(timelineStartTime: start.timelineStartTime)
        await microphoneTracks.start(timelineStartTime: start.timelineStartTime)
        await anglesStarted
        startSceneTimeline(scene: initialScene)
        cursorTracker.start(.init(directory: take.screenURL.deletingLastPathComponent(),
            configuration: .init(settings: settings, filter: pickedScreenFilter),
            captureFrame: { [weak screenRecorder] in screenRecorder?.cursorCaptureFrame },
            time: { [weak self] in
                guard let self, self.timelineSegmentStartedAt != nil else { return nil }
                return self.currentSceneTime()
            }))
        return start
    }

    func discardRecoveryJournal() {
        recoveryJournal?.discard()
        recoveryJournal = nil
    }

    func pause() {
        pauseSceneTimeline()
        switch mode {
        case .liveCompositor:
            liveCompositedRecorder.pause()
        case .captureRun(let captureRun):
            captureRun.pause()
            cameraAngleRun.pause()
            microphoneTrackRun.pause()
        case .idle:
            break
        }
    }

    func resume() {
        resumeSceneTimeline()
        switch mode {
        case .liveCompositor:
            liveCompositedRecorder.resume()
        case .captureRun(let captureRun):
            captureRun.resume()
            cameraAngleRun.resume()
            microphoneTrackRun.resume()
        case .idle:
            break
        }
    }

    func stop() async throws -> TakeRecordingStopOutcome {
        let cursorFiles = cursorTracker.stop()
        pauseSceneTimeline()
        switch mode {
        case .liveCompositor:
            let (completion, warning) = try await stopLiveCompositor()
            await cursorFiles.value
            return .liveComposited(completion, warning: warning)
        case .captureRun:
            let summary = await stopCaptureRun()
            await cursorFiles.value
            return .sourceFiles(summary)
        case .idle:
            resetSceneTimeline()
            return .none
        }
    }

    private func stopLiveCompositor() async throws -> (MediaWriterCompletion, warning: String?) {
        defer {
            mode = .idle
            resetSceneTimeline()
        }
        do {
            return (try await liveCompositedRecorder.stop(), nil)
        } catch let stopFailure as CaptureSourceStopFailure {
            return (
                stopFailure.completion,
                CaptureSourceRun.sourceStopFailureDescription(stopFailure.underlyingError)
            )
        }
    }

    private func stopCaptureRun() async -> CaptureSourceRunSummary {
        guard case .captureRun(let captureRun) = mode else {
            return CaptureSourceRunSummary(completions: [:])
        }
        mode = .idle
        captureRun.onStopProgress = onStopProgress
        let microphones = microphoneTrackRun
        microphoneTrackRun = .none
        async let angleFailures = stopCameraAngles()
        async let microphonesStopped: Void = microphones.stop()
        var summary = await captureRun.stop()
        summary.cameraAngleFailures = await angleFailures
        await microphonesStopped
        let onStopProgress = onStopProgress
        return await microphones.mergeIntoTake(summary) { fraction in
            Task { @MainActor in
                onStopProgress?(.init(phase: .synchronizingAudio, completed: 1, total: 1, pendingSources: [],
                                      synchronizationProgress: fraction))
            }
        }
    }

    /// Ends one extra microphone early when its device is unplugged during a take.
    func stopMicrophoneTrack(deviceID: String) async {
        await microphoneTrackRun.stopTrack(deviceID: deviceID)
    }

    private func stopCameraAngles() async -> [String] {
        let run = cameraAngleRun
        cameraAngleRun = .none
        return await run.stop()
    }

    func stopAnyActiveRecording() async {
        cursorTracker.stop()
        switch mode {
        case .liveCompositor:
            do {
                _ = try await liveCompositedRecorder.stop()
            } catch {
                CaptureLog.failure(.init(what: "Stopping the recording on quit", error: error))
            }
        case .captureRun(let captureRun):
            _ = await captureRun.stop()
        case .idle:
            break
        }
        _ = await stopCameraAngles()
        await microphoneTrackRun.stop()
        microphoneTrackRun = .none
        mode = .idle
        resetSceneTimeline()
    }

    func reset() {
        cursorTracker.stop()
        mode = .idle
        resetSceneTimeline()
    }

    func updateScene(_ scene: RecordingScene, transition: RecordingSceneTransition = .cut) {
        if isUsingLiveCompositor {
            liveCompositedRecorder.updateScene(scene, transition: transition)
        }
    }

    func updateScreenCapture(settings: RecordingSettings, pickedScreenFilter: SCContentFilter?) async throws {
        switch mode {
        case .liveCompositor:
            try await liveCompositedRecorder.updateScreenCapture(
                settings: settings,
                filter: pickedScreenFilter
            )
        case .captureRun(let captureRun):
            try await captureRun.updateScreenCapture(
                settings: settings,
                pickedScreenFilter: pickedScreenFilter
            )
            cursorTracker.update(.init(settings: settings, filter: pickedScreenFilter))
        case .idle:
            break
        }
    }

    /// Shows or hides BlitzRecorder in the take by changing only the screen capture's filter.
    func updateRecorderVisibility(settings: RecordingSettings, pickedScreenFilter: SCContentFilter?) async throws {
        switch mode {
        case .liveCompositor:
            try await liveCompositedRecorder.updateScreenCapture(settings: settings, filter: pickedScreenFilter)
        case .captureRun(let captureRun):
            try await captureRun.updateScreenOnly(settings: settings, pickedScreenFilter: pickedScreenFilter)
        case .idle:
            break
        }
    }

    func switchMicrophone(to deviceID: String) async throws {
        switch mode {
        case .liveCompositor:
            try await liveCompositedRecorder.switchMicrophone(to: deviceID)
        case .captureRun(let captureRun):
            try await captureRun.switchMicrophone(to: deviceID)
        case .idle:
            throw RecorderError.microphoneUnavailable
        }
    }

    func startEnabledSources(settings: RecordingSettings, pickedScreenFilter: SCContentFilter?) async throws {
        guard case .captureRun(let captureRun) = mode else { return }
        try await captureRun.startEnabledSources(
            settings: settings,
            pickedScreenFilter: pickedScreenFilter
        )
        cursorTracker.update(.init(settings: settings, filter: pickedScreenFilter))
    }

    func startSceneTimeline(settings: RecordingSettings) {
        startSceneTimeline(scene: RecordingScene(settings: settings))
    }

    private func startSceneTimeline(scene: RecordingScene) {
        timelineAccumulatedSeconds = 0
        timelineSegmentStartedAt = Date()
        sceneEvents = [
            RecordingSceneEvent(time: 0, scene: scene)
        ]
    }

    func pauseSceneTimeline() {
        guard let timelineSegmentStartedAt else { return }
        timelineAccumulatedSeconds += Date().timeIntervalSince(timelineSegmentStartedAt)
        self.timelineSegmentStartedAt = nil
    }

    func resumeSceneTimeline() {
        guard timelineSegmentStartedAt == nil else { return }
        timelineSegmentStartedAt = Date()
    }

    func resetSceneTimeline() {
        sceneEvents = []
        timelineSegmentStartedAt = nil
        timelineAccumulatedSeconds = 0
    }

    func appendSceneEventIfNeeded(
        _ scene: RecordingScene,
        state: RecordingState,
        transition: RecordingSceneTransition = .cut
    ) {
        let pendingEvent = pendingSceneEvent(scene: scene, transition: transition)
        appendPendingSceneEvent(pendingEvent, state: state)
    }

    func pendingSceneEvent(
        scene: RecordingScene,
        transition: RecordingSceneTransition
    ) -> PendingRecordingSceneEvent {
        PendingRecordingSceneEvent(
            time: currentSceneTime(),
            scene: scene,
            transition: transition
        )
    }

    func appendPendingSceneEvent(_ pendingEvent: PendingRecordingSceneEvent, state: RecordingState) {
        guard state == .recording || state == .paused || state == .finishing else { return }
        let scene = pendingEvent.scene
        if let last = sceneEvents.last, last.scene == scene {
            if pendingEvent.time < last.time {
                sceneEvents[sceneEvents.count - 1] = RecordingSceneEvent(
                    time: pendingEvent.time,
                    scene: scene,
                    transition: pendingEvent.transition
                )
            }
            return
        }

        let eventTime = pendingEvent.time
        let event = RecordingSceneEvent(
            time: eventTime,
            scene: scene,
            transition: pendingEvent.transition
        )
        if let last = sceneEvents.last,
           abs(last.time - eventTime) < 0.05 {
            sceneEvents[sceneEvents.count - 1] = event
        } else {
            sceneEvents.append(event)
        }
    }

    func localCaptureSettings(_ settings: RecordingSettings, usesRemoteCamera: Bool) -> RecordingSettings {
        guard usesRemoteCamera else { return settings }
        var localSettings = settings
        localSettings.enabledSources.remove(.camera)
        return localSettings
    }

    static func shouldUseLiveCompositor(settings: RecordingSettings, isRemoteCameraSelected: Bool) -> Bool {
        !settings.savesSourceFiles
            && !settings.chromePrivacy.enabled
            && !settings.removesCameraBackgroundAfterRecording
            && settings.cameraGrade.isNeutral
            && !isRemoteCameraSelected
    }

    /// Seconds recorded so far on the take timeline; it stops moving while paused.
    var recordingTimelineSeconds: TimeInterval { currentSceneTime() }

    private func currentSceneTime() -> TimeInterval {
        guard let timelineSegmentStartedAt else {
            return timelineAccumulatedSeconds
        }
        return timelineAccumulatedSeconds + Date().timeIntervalSince(timelineSegmentStartedAt)
    }
}
