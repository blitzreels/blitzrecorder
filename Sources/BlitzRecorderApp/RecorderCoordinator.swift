import AppKit
import AVFoundation
import BlitzRecorderCore
import CoreMedia
import Foundation
import os
import ScreenCaptureKit

let exportLog = Logger(subsystem: "dev.blitzreels.blitzrecorder", category: "export")

@MainActor
final class RecorderCoordinator {
    let accessController: AccessController
    let permissionGate: PermissionGate
    let studio: RecorderStudioConfiguration
    let projectLibrary = ProjectLibraryStore()
    /// One transcription queue for every window, so a recording is never transcribed twice at once.
    let transcription = LocalTranscriptionController()
    lazy var remoteCamera = RemoteIPhoneCameraSession(
        readSettings: { [weak self] in
            self?.settings ?? RecordingSettings()
        },
        saveSettings: { [weak self] settings in
            self?.settings = settings
            self?.persistSettings()
        },
        screenAspectRatio: { [weak self] in
            self?.currentScreenSourceAspectRatio() ?? SceneLayout.defaultScreenAspectRatio
        },
        canAttemptPendingImports: { [weak self] in
            self?.state == .idle || self?.state == .finishing
        }
    )
    private let capture: RecorderCaptureRuntime

    var state: RecordingState { capture.state }
    var settings: RecordingSettings {
        get { studio.settings }
        set { studio.settings = newValue }
    }
    var sceneLibrary: SceneLibrary {
        get { studio.sceneLibrary }
        set { studio.sceneLibrary = newValue }
    }
    var activeTakeSettings: RecordingSettings? { capture.recordingSession.activeTakeSettings }
    var lastTake: RecordingTake? { capture.lastTake }
    var screenSourceSelection: ScreenSourceSelection { studio.screenSourceSelection }
    var currentPickedScreenSourceAspectRatio: CGFloat? {
        get { studio.currentPickedScreenSourceAspectRatio }
        set { studio.currentPickedScreenSourceAspectRatio = newValue }
    }
    var isEditingScreenCrop: Bool {
        get { studio.isEditingScreenCrop }
        set { studio.isEditingScreenCrop = newValue }
    }
    var screenContentSelectionRevision: Int { capture.screenContentSelectionRevision }
    var screenWindowGeometryRevision: Int { capture.screenWindowGeometryRevision }
    var isScreenPreviewRunning: Bool { capture.isScreenPreviewRunning }
    var hasActivePickedScreenContent: Bool { capture.hasActivePickedScreenContent }
    var hasActiveScreenSourceSelection: Bool { capture.hasActiveScreenSourceSelection }
    var activePickedScreenContentKind: ScreenSourceBinding.Kind? { capture.activePickedScreenContentKind }
    var isSwitchingScreenSource: Bool { capture.screenReconfiguration.pickerTransactionTask != nil }

    var onStateChanged: ((RecordingState) -> Void)? {
        didSet {
            capture.onStateChanged = { [weak self] state in
                self?.onStateChanged?(state)
                self?.syncRemoteCameraStudioHUD(force: true)
            }
        }
    }
    var onMessage: ((String) -> Void)? {
        didSet {
            #if DEBUG
            let onMessage = onMessage
            capture.onMessage = { message in
                MCPDebugCameraService.shared.record(message)
                onMessage?(message)
            }
            #else
            capture.onMessage = onMessage
            #endif
        }
    }
    var onScreenWindowFitMessage: ((String) -> Void)? {
        didSet { capture.onScreenWindowFitMessage = onScreenWindowFitMessage }
    }
    var onSavedRecording: ((SavedRecordingOutput) -> Void)? {
        didSet { capture.onSavedRecording = onSavedRecording }
    }
    var onPostRecordingProject: ((PostRecordingProjectOutput) -> Void)? {
        didSet { capture.onPostRecordingProject = onPostRecordingProject }
    }
    var onRecordingRecovery: ((RecordingRecoveryOutput) -> Void)? {
        didSet { capture.onRecordingRecovery = onRecordingRecovery }
    }
    var onCaptureStopProgress: ((CaptureStopProgress?) -> Void)? {
        didSet { capture.onCaptureStopProgress = onCaptureStopProgress }
    }
    var onDiskSpaceNotice: ((RecordingDiskSpace.Notice?) -> Void)? {
        didSet { capture.onDiskSpaceNotice = onDiskSpaceNotice }
    }
    var onRenderProgress: ((Double) -> Void)? {
        didSet { capture.onRenderProgress = onRenderProgress }
    }
    var isExporting: Bool { capture.recordingSession.isExporting }
    var onExportProgress: ((Double) -> Void)? {
        didSet { capture.onExportProgress = onExportProgress }
    }
    var onExportProjectChanged: ((URL?) -> Void)? {
        didSet { capture.onExportProjectChanged = onExportProjectChanged }
    }
    var onExportFailure: ((String?) -> Void)? {
        didSet { capture.onExportFailure = onExportFailure }
    }
    var onRuleOfThirdsOverlayChanged: ((Bool) -> Void)?
    var onSocialSafeZoneOverlayChanged: ((SocialVideoSafeZone) -> Void)?
    var onScreenCaptureConfigurationChanged: (() -> Void)? {
        didSet { capture.onScreenCaptureConfigurationChanged = onScreenCaptureConfigurationChanged }
    }
    var onCameraConfigurationChanged: (() -> Void)? {
        didSet { capture.onCameraConfigurationChanged = onCameraConfigurationChanged }
    }
    var onRequestForeground: (() -> Void)? {
        didSet { capture.onRequestForeground = onRequestForeground }
    }
    var onLiveScreenPreviewFrame: ScreenPreviewer.FrameHandler? {
        didSet { capture.onLiveScreenPreviewFrame = onLiveScreenPreviewFrame }
    }
    var onLocalCameraPreviewSampleBuffer: ((CMSampleBuffer, Int, Int) -> Void)? {
        didSet { capture.onLocalCameraPreviewSampleBuffer = onLocalCameraPreviewSampleBuffer }
    }
    var onLocalCameraThumbnailSampleBuffer: CameraRecorder.ThumbnailHandler? {
        didSet { capture.cameraRecorder.setThumbnailHandler(onLocalCameraThumbnailSampleBuffer) }
    }

    private let defaults: UserDefaults
    var livePreviewPreference: LivePreviewPreference { LivePreviewPreference(defaults: defaults) }
    private enum TeleprompterPreferenceKey {
        static let enabled = "remoteCamera.teleprompter.enabled"
        static let text = "remoteCamera.teleprompter.text"
        static let size = "remoteCamera.teleprompter.size"
    }

    /// BlitzRecorder Camera composes every camera frame itself, so Live needs them all.
    var keepsCameraFramesForLiveOutput = false {
        didSet {
            if oldValue != keepsCameraFramesForLiveOutput {
                syncRemoteCameraStudioHUD(force: true)
            }
        }
    }

    var isRemoteCameraTeleprompterEnabled: Bool = false {
        didSet {
            guard oldValue != isRemoteCameraTeleprompterEnabled else { return }
            defaults.set(isRemoteCameraTeleprompterEnabled, forKey: TeleprompterPreferenceKey.enabled)
            syncRemoteCameraStudioHUD(force: true)
        }
    }

    var remoteCameraTeleprompterText: String = "" {
        didSet {
            guard oldValue != remoteCameraTeleprompterText else { return }
            defaults.set(remoteCameraTeleprompterText, forKey: TeleprompterPreferenceKey.text)
            syncRemoteCameraStudioHUD(force: true)
        }
    }

    var remoteCameraTeleprompterSize: RemoteCameraTeleprompterSize = .regular {
        didSet {
            guard oldValue != remoteCameraTeleprompterSize else { return }
            defaults.set(remoteCameraTeleprompterSize.rawValue, forKey: TeleprompterPreferenceKey.size)
            syncRemoteCameraStudioHUD(force: true)
        }
    }

    private var effectiveRemoteCameraTeleprompterText: String? {
        guard isRemoteCameraTeleprompterEnabled else { return nil }
        let trimmed = remoteCameraTeleprompterText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : remoteCameraTeleprompterText
    }
    private var latestMicrophoneLevel: Double = 0

    var cameraPreviewNeedsEveryFrame: Bool {
        settings.sceneLayout.cameraMask == .popout || !settings.cameraGrade.isNeutral || keepsCameraFramesForLiveOutput
    }

    func setCameraPopoutPreviewEnabled(_ enabled: Bool) {
        let enabled = enabled || keepsCameraFramesForLiveOutput
        capture.cameraRecorder.setPopoutPreviewEnabled(enabled && !settings.cameraFeeds.usesCameraAngle)
        capture.cameraAngles.setPopoutPreviewDevice(enabled
            ? settings.cameraAngleDeviceID(role: settings.cameraFeeds.camera) : nil)
        if keepsCameraFramesForLiveOutput, let secondCamera = settings.cameraAngleDeviceID(role: settings.cameraFeeds.secondCamera) {
            capture.cameraAngles.setThumbnailEveryFrame(deviceID: secondCamera)
        }
    }
    var onRemoteCameraPreviewFrame: ((CGImage) -> Void)?
    var onRemoteCameraPreviewSampleBuffer: ((CMSampleBuffer, Int, Int) -> Void)?
    var onRemoteCameraPreviewReset: ((String) -> Void)?
    var onRemoteCameraPairingCodeRequested: ((String) -> String?)?
    var onAudioLevel: ((CaptureSource, Float) -> Void)? {
        didSet {
            capture.onAudioLevel = { [weak self] source, level in
                self?.onAudioLevel?(source, level)
                if source == .microphone {
                    self?.noteMicrophoneLevelForRemoteHUD(Double(level))
                }
            }
        }
    }

    init(accessController: AccessController, defaults: UserDefaults? = nil) {
        self.accessController = accessController
        let resolvedDefaults = defaults ?? .standard
        self.defaults = resolvedDefaults
        self.isRemoteCameraTeleprompterEnabled = resolvedDefaults.bool(forKey: TeleprompterPreferenceKey.enabled)
        self.remoteCameraTeleprompterText = resolvedDefaults.string(forKey: TeleprompterPreferenceKey.text) ?? ""
        self.remoteCameraTeleprompterSize = resolvedDefaults.string(forKey: TeleprompterPreferenceKey.size)
            .flatMap(RemoteCameraTeleprompterSize.init(rawValue:)) ?? .regular
        permissionGate = PermissionGate()
        let recents = ScreenSourcePickerRecents(defaults: resolvedDefaults)
        studio = RecorderStudioConfiguration(defaults: defaults)
        capture = RecorderCaptureRuntime(studio: studio, permissionGate: permissionGate, recents: recents)
        bindStudioCallbacks()
        recents.record(settings.screenSourceBinding)
        capture.remoteCamera = remoteCamera
        remoteCamera.onMessage = { [weak self] message in
            #if DEBUG
            MCPDebugCameraService.shared.record(message)
            #endif
            self?.onMessage?(message)
        }
        remoteCamera.onCameraConfigurationChanged = { [weak self] in
            self?.capture.refitCameraInsetToCurrentCamera()
            self?.syncRemoteCameraStudioHUD(force: true)
            self?.onCameraConfigurationChanged?()
        }
        remoteCamera.onStudioAction = { [weak self] action in
            self?.handleRemoteCameraStudioAction(action)
        }
        remoteCamera.onPreviewFrame = { [weak self] image in
            self?.onRemoteCameraPreviewFrame?(image)
        }
        remoteCamera.onPreviewSampleBuffer = { [weak self] sampleBuffer, width, height in
            self?.onRemoteCameraPreviewSampleBuffer?(sampleBuffer, width, height)
        }
        remoteCamera.onPreviewReset = { [weak self] message in
            self?.onRemoteCameraPreviewReset?(message)
        }
        remoteCamera.onPairingCodeRequested = { [weak self] deviceName in
            self?.onRemoteCameraPairingCodeRequested?(deviceName)
        }
        capture.bindCaptureEngine()
        bindLiveNotes()
        // A paired iPhone may come back as the camera, so look for it without waiting to be asked.
        if RemoteCameraProviderID.isRemote(settings.selectedCameraID) || !settings.trustedRemoteCameraServiceIDs.isEmpty {
            startRemoteCameraDiscoveryIfNeeded()
        }
        if capture.refitCameraInsetFrameForCurrentSource() {
            persistSettings()
        }
    }

    func localCameraFrameHealthIssue() -> LocalCameraFrameHealthIssue? {
        capture.cameraRecorder.currentFrameHealthIssue()
    }

    func noteMicrophoneLevelForRemoteHUD(_ level: Double) {
        latestMicrophoneLevel = min(1, max(0, level))
        syncRemoteCameraStudioHUD(force: false)
    }

    func syncRemoteCameraStudioHUD(force: Bool) {
        guard isRemoteCameraSelected else { return }
        let isRecording = state == .recording || state == .paused
        let isMicMuted = !settings.enabledSources.contains(.microphone)
        let micLevel = isMicMuted ? 0 : latestMicrophoneLevel
        let hud = RemoteCameraStudioHUD(
            isRecording: isRecording,
            isPaused: state == .paused,
            micLevel: micLevel,
            isMicMuted: isMicMuted,
            isMicClipping: !isMicMuted && micLevel >= 0.94,
            cropRect: remoteCameraNormalizedCropRect(),
            teleprompterText: effectiveRemoteCameraTeleprompterText,
            teleprompterSize: effectiveRemoteCameraTeleprompterText == nil ? nil : remoteCameraTeleprompterSize,
            highQualityMonitor: keepsCameraFramesForLiveOutput || remoteCamera.isUSBCompanionAttached
        )
        remoteCamera.sendStudioHUD(hud, force: force)
    }

    private func remoteCameraNormalizedCropRect() -> RemoteCameraNormalizedRect? {
        let visibleW = max(0.25, min(1, 1 - Double(settings.cameraCropAmount.x)))
        let visibleH = max(0.25, min(1, 1 - Double(settings.cameraCropAmount.y)))
        guard visibleW < 0.99 || visibleH < 0.99 else { return nil }
        let marginX = 1 - visibleW
        let marginY = 1 - visibleH
        let x = marginX * (0.5 + 0.5 * max(-1, min(1, Double(settings.cameraCropPosition.x))))
        let y = marginY * (0.5 + 0.5 * max(-1, min(1, Double(settings.cameraCropPosition.y))))
        return RemoteCameraNormalizedRect(x: x, y: y, width: visibleW, height: visibleH)
    }

    private func handleRemoteCameraStudioAction(_ action: RemoteCameraStudioAction) {
        switch action {
        case .markMoment:
            guard state == .recording || state == .paused else { return }
            LiveCallSession.shared.mark()
            onMessage?("Moment marked from iPhone.")
        case .togglePause:
            if state == .recording {
                pause()
                syncRemoteCameraStudioHUD(force: true)
            } else if state == .paused {
                resume()
                syncRemoteCameraStudioHUD(force: true)
            }
        }
    }

    func persistSettings(saveSceneSnapshot: Bool = true) {
        studio.persist(saveSceneSnapshot: saveSceneSnapshot)
        syncRemoteCameraStudioHUD(force: false)
    }

    #if DEBUG
    func probeLocalCameraDelivery() async throws -> CameraDeliverySnapshot? {
        try await capture.cameraRecorder.probeDelivery(settings: settings)
    }
    #endif

    func cameraPreviewLayer() async throws -> AVCaptureVideoPreviewLayer {
        try await capture.cameraPreviewLayer()
    }

    func prewarmLocalCameraPreviewIfAuthorized() {
        capture.prewarmLocalCameraPreviewIfAuthorized()
    }

    /// Mirroring changes the recorded camera file, so it only changes between takes.
    func setMirrorsCamera(_ mirrored: Bool) {
        guard state == .idle, settings.mirrorsCamera != mirrored else { return }
        settings.mirrorsCamera = mirrored
        persistSettings(saveSceneSnapshot: false)
        capture.setCameraMirrored(mirrored)
    }

    func startScreenPreview(frameHandler: @escaping ScreenPreviewer.FrameHandler) async throws {
        try await capture.startScreenPreview(frameHandler: frameHandler)
    }

    func stopScreenPreview() async { await capture.stopScreenPreview() }
    func stopCameraPreview() async { await capture.stopCameraPreview() }
    func shutdown() async {
        studio.liveMicrophone.stop()
        await capture.shutdown()
    }
    func suspendIdleCaptureResources() async { await capture.suspendIdleCaptureResources() }
    func resumeIdleAudioLevelMonitoring() async { await capture.resumeIdleAudioLevelMonitoring() }

    func startCameraCutoutPreview(frameHandler: @escaping CameraCutoutPreviewer.FrameHandler) async throws {
        try await capture.startCameraCutoutPreview(frameHandler: frameHandler)
    }

    func previewSceneLayout(_ sceneLayout: SceneLayout) {
        capture.previewSceneLayout(sceneLayout)
    }

    var canChangeSourceVisibility: Bool { state == .idle || capture.takeRecording.isUsingLiveCompositor }

    func setSource(_ source: CaptureSource, enabled: Bool) { capture.setSource(source, enabled: enabled) }
    func uniqueOutputURL(_ url: URL) -> URL { capture.uniqueOutputURL(url) }
    func setMicrophone(id: String?) { capture.setMicrophone(id: id) }
    func hasScreenCaptureAccess() -> Bool { capture.hasScreenCaptureAccess() }
    func recordingReadiness() -> RecordingReadiness { capture.recordingReadiness() }
    func setLocalCameraRuntimeState(_ state: LocalCameraRuntimeState) {
        capture.setLocalCameraRuntimeState(state)
    }
    func requestPermissionsForEnabledSources() async { await capture.requestPermissionsForEnabledSources() }
    func availableCameras() -> [SourceOption] { capture.availableCameras() }
    func availableMicrophones() -> [SourceOption] { capture.availableMicrophones() }
    let usbCameraControls = USBCameraControlsModel()
    var mainLocalCameraDeviceID: String? { capture.mainLocalCameraDeviceID }
    func addCameraAngle(deviceID: String) { capture.addCameraAngle(deviceID: deviceID) }
    func replaceCameraAngle(_ replacement: CameraAngleReplacement) { capture.replaceCameraAngle(replacement) }
    func removeCameraAngle(deviceID: String) { capture.removeCameraAngle(deviceID: deviceID) }
    func dropCameraAngleUsedAsMainCamera() { capture.dropCameraAngleUsedAsMainCamera() }
    var mainMicrophoneDeviceID: String? { capture.mainMicrophoneDeviceID }
    func addMicrophoneTrack(deviceID: String) { capture.addMicrophoneTrack(deviceID: deviceID) }
    func replaceMicrophoneTrack(_ replacement: MicrophoneTrackReplacement) { capture.replaceMicrophoneTrack(replacement) }
    func removeMicrophoneTrack(deviceID: String) { capture.removeMicrophoneTrack(deviceID: deviceID) }
    var onActiveMicrophoneChanged: ((String?) -> Void)? {
        get { capture.onActiveMicrophoneChanged }
        set { capture.onActiveMicrophoneChanged = newValue }
    }
    var onMicrophoneTrackLevel: ((String, Float) -> Void)? {
        get { capture.microphoneTracks.levelHandler }
        set { capture.microphoneTracks.levelHandler = newValue }
    }
    func cameraAnglePreviewLayer(deviceID: String) async throws -> AVCaptureVideoPreviewLayer {
        try await capture.cameraAnglePreviewLayer(deviceID: deviceID)
    }
    func stopCameraAnglePreview(deviceID: String) { capture.stopCameraAnglePreview(deviceID: deviceID) }
    func setCameraAngleThumbnailHandler(deviceID: String, handler: @escaping CameraRecorder.ThumbnailHandler) {
        capture.setCameraAngleThumbnailHandler(deviceID: deviceID, handler: handler)
    }
    func selectedMicrophoneName() -> String { capture.selectedMicrophoneName() }
    func start(takeTitle: String?) { capture.start(takeTitle: takeTitle) }
    func pause() { capture.pause() }
    func resume() { capture.resume() }
    func stop() { capture.stop() }
    var recordingTimelineSeconds: TimeInterval { capture.takeRecording.recordingTimelineSeconds }
    func refreshAudioLevelMonitoring() { capture.refreshAudioLevelMonitoring() }
    func mergeLastTake() { capture.mergeLastTake() }
    func exportProject(_ request: ProjectExportRequest) { capture.exportProject(request) }
    func exportProjectForAgent(_ request: ProjectExportRequest) async throws -> SavedRecordingOutput {
        try await capture.exportProjectForAgent(request)
    }
    func updateProjectScene(
        at projectURL: URL,
        eventIndex: Int,
        correction: RecordingProjectSceneCorrection
    ) throws -> RecordingProject {
        try capture.updateProjectScene(at: projectURL, eventIndex: eventIndex, correction: correction)
    }
    func updateProjectScene(
        at projectURL: URL,
        eventIndex: Int,
        mutate: (inout RecordingScene) -> Void
    ) throws -> RecordingProject {
        try capture.updateProjectScene(at: projectURL, eventIndex: eventIndex, mutate: mutate)
    }
    func insertProjectSceneEvent(at projectURL: URL, time: Double) throws -> RecordingProject {
        try capture.insertProjectSceneEvent(at: projectURL, time: time)
    }
    func removeProjectSceneEvent(at projectURL: URL, eventIndex: Int) throws -> RecordingProject {
        try capture.removeProjectSceneEvent(at: projectURL, eventIndex: eventIndex)
    }
    func renameProjectCameraAngle(_ rename: TakeFileStore.CameraAngleRename) throws -> RecordingProject {
        try capture.renameProjectCameraAngle(rename)
    }
    func updateProjectProgramAudio(_ change: TakeFileStore.ProgramAudioChange) throws -> RecordingProject {
        try capture.updateProjectProgramAudio(change)
    }
    func restoreProjectSceneTimeline(
        _ request: RecordingProjectSceneRestoreRequest
    ) throws -> RecordingProject {
        try capture.restoreProjectSceneTimeline(request)
    }
    func updateProjectEditorState(
        _ request: RecordingProjectEditorStateUpdateRequest
    ) throws -> RecordingProject {
        try capture.updateProjectEditorState(request)
    }
    func updateProjectTimelineEdits(
        _ request: RecordingProjectTimelineEditsUpdateRequest
    ) throws -> RecordingProject {
        try capture.updateProjectTimelineEdits(request)
    }
    func zoomIn() { capture.zoomIn() }
    func zoomOut() { capture.zoomOut() }
    func resetZoom() { capture.resetZoom() }
    func openOutputFolder() { capture.openOutputFolder() }

    func setScreenSource(_ binding: ScreenSourceBinding, autoFitWindowZoom: CGFloat? = nil) {
        capture.setScreenSource(binding, autoFitWindowZoom: autoFitWindowZoom)
    }
    func targetWindowInfo() throws -> TargetWindowInfo { try capture.targetWindowInfo() }
    func applyRecorderVisibilityToTake() { capture.applyRecorderVisibilityToTake() }
    func fitFrontWindowForShorts() { capture.fitFrontWindowForShorts() }
    func fitScreenItemToFrontWindow() { capture.fitScreenItemToFrontWindow() }
    func fitFrontWindowForShorts(zoom: CGFloat) { capture.fitFrontWindowForShorts(zoom: zoom) }
    func fitScreenSourceWindow(_ binding: ScreenSourceBinding, zoom: CGFloat) {
        capture.fitScreenSourceWindow(binding, zoom: zoom)
    }
    func fitPickedScreenWindowToSlot(zoom: CGFloat) { capture.fitPickedScreenWindowToSlot(zoom: zoom) }
    func cancelPendingScreenWindowFits() { capture.cancelPendingScreenWindowFits() }
    func resetWindowFitLoopGuard() { capture.resetWindowFitLoopGuard() }
    func zoomScreenSourceContent(_ direction: AppContentZoomDirection) {
        capture.zoomScreenSourceContent(direction)
    }
    func resizeTargetWindow(widthDelta: CGFloat, heightDelta: CGFloat) {
        capture.resizeTargetWindow(widthDelta: widthDelta, heightDelta: heightDelta)
    }
    func setTargetWindowSize(width: CGFloat, height: CGFloat) {
        capture.setTargetWindowSize(width: width, height: height)
    }
    func currentScreenSourceAspectRatio() -> CGFloat { capture.currentScreenSourceAspectRatio() }
    func currentCameraSourceAspectRatio() -> CGFloat { capture.currentCameraSourceAspectRatio() }
    func selectScreenCrop() async throws { try await capture.selectScreenCrop() }
    func availableDisplays() async -> [SourceOption] { await capture.availableDisplays() }
    func availableScreenSources() async -> [ScreenSourceOption] { await capture.availableScreenSources() }
    func screenSourceThumbnail(_ binding: ScreenSourceBinding) async -> NSImage? {
        await capture.screenSourceThumbnail(binding)
    }
    func pickScreenContent() async throws { try await capture.pickScreenContent() }
    func pickScreenSource() async throws { try await capture.pickScreenSource() }
    func pickFullScreenSource() async throws { try await capture.pickFullScreenSource() }

    static func readableScreenApplicationName(_ name: String?) -> String? {
        ScreenSourceCatalog.readableApplicationName(name)
    }
    static func screenApplicationKey(
        bundleIdentifier: String?,
        processID: pid_t?,
        applicationName: String?
    ) -> String {
        ScreenSourceCatalog.applicationKey(
            bundleIdentifier: bundleIdentifier,
            processID: processID,
            applicationName: applicationName
        )
    }
    static func isIgnoredScreenApplication(
        bundleIdentifier: String?,
        applicationName: String?
    ) -> Bool {
        ScreenSourceCatalog.isIgnoredApplication(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName
        )
    }
    static func isIgnoredScreenWindow(
        bundleIdentifier: String?,
        applicationName: String?,
        title: String?
    ) -> Bool {
        ScreenSourceCatalog.isIgnoredWindow(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            title: title
        )
    }
    static func readableScreenWindowTitle(_ title: String?) -> String? {
        ScreenSourceCatalog.readableWindowTitle(title)
    }

    func bindStudioCallbacks() {
        studio.recordingState = { [weak self] in self?.state ?? .idle }
        studio.screenAspectRatio = { [weak self] in
            self?.currentScreenSourceAspectRatio() ?? SceneLayout.defaultScreenAspectRatio
        }
        studio.cameraAspectRatio = { [weak self] in
            self?.currentCameraSourceAspectRatio() ?? SceneLayout.cameraAspectRatio
        }
        studio.refitCameraInset = { [weak self] in
            self?.capture.refitCameraInsetFrameForCurrentSource() ?? false
        }
        studio.onMessage = { [weak self] message in self?.onMessage?(message) }
        studio.onScreenCaptureConfigurationChanged = { [weak self] in
            self?.onScreenCaptureConfigurationChanged?()
        }
        studio.onCameraConfigurationChanged = { [weak self] in
            self?.onCameraConfigurationChanged?()
        }
        studio.onRuleOfThirdsOverlayChanged = { [weak self] visible in
            self?.onRuleOfThirdsOverlayChanged?(visible)
        }
        studio.onSocialSafeZoneOverlayChanged = { [weak self] overlay in
            self?.onSocialSafeZoneOverlayChanged?(overlay)
        }
        studio.updateRecordingScene = { [weak self] transition in
            self?.capture.updateRecordingSceneIfNeeded(transition: transition)
        }
        studio.refreshAudio = { [weak self] in self?.capture.refreshAudioLevelMonitoring() }
        studio.autoFitSelectedScreenWindow = { [weak self] in
            self?.capture.autoFitSelectedScreenWindowToSceneSlot()
        }
    }
}

extension RecorderCoordinator {
    /// The call is transcribed and noted while it records, from the backup audio of the microphone and the call.
    /// When it stops, the moments marked during the call become chapters of the project.
    func bindLiveNotes() {
        capture.onTakeStarted = { [weak self] active in
            guard let self else { return }
            guard self.transcription.isLiveNotesEnabled else {
                self.capture.onTakeStopping = nil
                return
            }
            let sources = active.settings.enabledSources
            LiveCallSession.shared.start(.init(
                takeDirectory: active.take.scratchDirectory,
                microphoneURL: sources.contains(.microphone) ? active.take.audioURL : nil,
                systemAudioURL: sources.contains(.systemAudio) ? active.take.systemAudioURL : nil,
                language: self.transcription.selectedLanguage,
                readsScreen: self.transcription.liveNotesReadsScreen,
                unavailableReason: TakeRecordingRuntime.shouldUseLiveCompositor(
                    settings: active.settings, isRemoteCameraSelected: self.capture.isRemoteCameraSelected
                ) ? "Live notes need separate audio tracks. Turn on Keep source tracks in Settings → Recording." : nil,
                timelineSeconds: { [weak self] in self?.capture.takeRecording.recordingTimelineSeconds ?? 0 }
            ))
            self.capture.onTakeStopping = {
                Task {
                    let marks = await LiveCallSession.shared.finish()
                    await Self.addChapters(.init(marks: marks, take: active))
                }
            }
        }
    }

    struct MarkedChapters: Sendable {
        let marks: [LiveMark]
        let take: RecordingSessionActiveTake
    }

    static let projectWaitSeconds = 600.0

    /// Adds marked moments as chapters once the stopped take's project is saved, which can take a while.
    nonisolated static func addChapters(_ request: MarkedChapters) async {
        guard !request.marks.isEmpty else { return }
        let projectURL = request.take.take.projectURL
        let started = Date()
        while !FileManager.default.fileExists(atPath: projectURL.path) {
            guard Date().timeIntervalSince(started) < projectWaitSeconds else { return }
            try? await Task.sleep(for: .seconds(2))
        }
        let addition = TakeFileStore.ChapterAddition(
            projectURL: projectURL,
            chapters: request.marks.map {
                RecordingProject.ChapterSnapshot(time: $0.time, title: $0.title ?? "Marked moment", summary: $0.summary)
            },
            baseSettings: request.take.settings
        )
        do {
            _ = try await Task.detached(priority: .utility) { try TakeFileStore().addProjectChapters(addition) }.value
        } catch {
            CaptureLog.note("Marked moments could not be added as chapters: \(error.localizedDescription)")
        }
    }
}
