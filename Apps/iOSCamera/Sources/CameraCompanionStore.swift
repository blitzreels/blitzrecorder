import BlitzRecorderCore
import AVFoundation
import Foundation
import Observation
import UIKit

@Observable
@MainActor
final class CameraCompanionStore {
    let camera = CameraCaptureController()

    var connectionState: RemoteCameraConnectionState = .discovering {
        didSet { refreshEnergyPolicy() }
    }
    var pairedMacName: String?
    var recordingPhase: RemoteCameraRecordingPhase = .idle {
        didSet { refreshEnergyPolicy() }
    }
    var activeSettings = RemoteCameraSettings() {
        didSet {
            guard activeSettings != oldValue, let data = try? JSONEncoder().encode(activeSettings) else { return }
            UserDefaults.standard.set(data, forKey: Key.cameraSettings)
        }
    }
    var studioHUD: RemoteCameraStudioHUD? {
        didSet {
            if studioHUD?.teleprompterText != oldValue?.teleprompterText { refreshEnergyPolicy() }
        }
    }
    var statusMessage = "Waiting for Mac"
    var elapsedSeconds: Int = 0
    var freeStorageLabel = "Checking space"
    var thermalStateLabel = "Normal"
    var listeningPortLabel = "..."
    var pairingCode = "------"
    var pairingStep = CompanionPairingStep.waitingForMac
    var availableLenses: [RemoteCameraLens] = [.wide]
    var pendingRecordingCount = 0
    var pendingRecordings: [CameraPendingRecording] = []
    var keepsRecordingsAfterMacImport = false {
        didSet {
            guard oldValue != keepsRecordingsAfterMacImport else { return }
            UserDefaults.standard.set(keepsRecordingsAfterMacImport, forKey: Key.keepsRecordingsAfterMacImport)
        }
    }
    var transferProgressLabel = "Ready"
    var previewHealthLabel = "Waiting"
    var isCameraTabActive = true {
        didSet { refreshEnergyPolicy() }
    }
    var isStandaloneRecording = false {
        didSet { refreshEnergyPolicy() }
    }
    var isStandalonePaused = false
    var standaloneElapsedSeconds = 0
    var standaloneMarkedMoments: [Double] = []
    var standaloneTakeID: UUID?
    var standaloneTimer: Timer?
    var standaloneStatusBanner: String?
    var lastSavedStandaloneClip: CameraPendingRecording?
    var cameraAuthorizationDenied = false
    var framingGuide: StandaloneFramingGuide = .off {
        didSet {
            UserDefaults.standard.set(framingGuide.rawValue, forKey: Key.framingGuide)
        }
    }
    var teleprompter = StandaloneTeleprompterSettings() {
        didSet {
            guard teleprompter != oldValue, let data = try? JSONEncoder().encode(teleprompter) else { return }
            UserDefaults.standard.set(data, forKey: Key.teleprompter)
        }
    }
    var isTeleprompterScrolling = false {
        didSet { refreshEnergyPolicy() }
    }
    var teleprompterResetToken = 0
    var hasCompletedPairing: Bool {
        isPairedWithMac
    }
    var hasPairedMac: Bool {
        isPairedWithMac || connectionSession.hasTrustedMac
    }
    var isLiveCameraPreviewEnabled: Bool {
        camera.isPreviewRunning
    }
    var isTakeInProgress: Bool {
        if isStandaloneRecording { return true }
        switch recordingPhase {
        case .preparing, .recording, .stopping: return true
        case .idle, .transferring, .pendingImport, .failed: return false
        }
    }
    var transferFraction: Double? {
        activeTransferProgress?.fraction
    }
    var recordingPaused = false
    private var timer: Timer?
    private var keepAwakeTimer: Timer?
    private var previewHealthTimer: Timer?
    var activeRecordingURL: URL?
    private var activeTransferProgress: RemoteCameraTransferProgress?
    var isPairedWithMac = false
    private var settingsApplyTask: Task<Void, Never>?
    private var lastTelemeteredPreviewHealthState: CameraPreviewHealthTelemetryState?
    private var isSceneActive = true
    private var brightnessBeforeDimming: CGFloat?
    private var hasStarted = false
    private var lastTelemetrySentAt = Date.distantPast
    private var verificationWarning: String?
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
    private var isAsleep = false
    private var sleepEpoch = 0
    private var sleepBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let automaticRotation = CameraAutomaticRotationMonitor()
    @ObservationIgnored private lazy var connectionSession: CompanionConnectionSession = {
        let session = CompanionConnectionSession()
        session.isRecordingOnDisconnect = { [weak self] in
            self?.recordingRuntime.isRecording == true
        }
        session.onSnapshotChanged = { [weak self] snapshot in
            self?.applyConnectionSnapshot(snapshot)
        }
        session.onCommand = { [weak self] command in
            self?.handle(command)
        }
        session.onPairingCompleted = { [weak self] status in
            self?.completePairing(status: status)
        }
        session.onConnectionReplaced = { [weak self] in
            self?.cancelActiveTransfer(reason: "Mac connection replaced.")
        }
        session.onConnectionCancelled = { [weak self] in
            self?.cancelActiveTransfer(reason: "Mac not connected.", notifyMac: false)
        }
        session.onControlChannelClosed = { [weak self] in
            self?.cancelActiveTransfer(reason: "Mac connection closed.", notifyMac: false)
        }
        return session
    }()
    @ObservationIgnored private lazy var monitorPreviewPipeline: MonitorPreviewPipeline = {
        let pipeline = MonitorPreviewPipeline()
        pipeline.onHealthChanged = { [weak self] health in
            self?.previewHealthLabel = CameraDeviceStatus.previewHealthLabel(for: health)
            self?.camera.adaptMonitorPreview(to: health)
            self?.sendPreviewHealthTelemetryIfNeeded(health)
        }
        pipeline.onPublishAvailabilityChanged = { [weak self] canPublish in
            self?.camera.setMonitorPreviewDeliverySuspended(!canPublish)
        }
        pipeline.onVideoFrameDropped = { [weak self] in
            self?.camera.requestMonitorPreviewKeyFrame()
        }
        return pipeline
    }()
    @ObservationIgnored private lazy var pendingImportLibrary: CameraPendingImportLibrary = {
        CameraPendingImportLibrary(
            pendingRecordingURLs: { [camera] in
                camera.pendingRecordingURLs()
            },
            removeRecording: { [camera] url in
                camera.removeRecording(at: url)
            }
        )
    }()
    @ObservationIgnored private lazy var recordingRuntime: CameraCompanionRecordingRuntime = {
        let runtime = CameraCompanionRecordingRuntime(dependencies: CameraCompanionRecordingDependencies(
            sendEvent: { [weak self] event in
                self?.send(event)
            },
            requestTelemetry: { [weak self] in
                self?.sendTelemetry()
            },
            elapsedSeconds: { [weak self] in
                self?.elapsedSeconds ?? 0
            },
            waitForSettingsApplication: { [weak self] in
                await self?.settingsApplyTask?.value
            },
            ensureCameraActive: { [weak self] in
                guard let self else { return false }
                return await self.ensureCameraActiveForMac()
            },
            waitForCaptureReadiness: { [weak self] timeoutSeconds in
                guard let self else { return }
                if let timeoutSeconds {
                    await self.camera.waitForCaptureReadiness(timeoutSeconds: timeoutSeconds)
                } else {
                    await self.camera.waitForCaptureReadiness()
                }
            },
            isCameraRecording: { [weak self] in
                self?.camera.isRecording ?? false
            },
            currentConfiguration: { [weak self] in
                guard let self else {
                    return CameraCompanionRecordingConfigurationSnapshot(
                        settings: RemoteCameraSettings(),
                        format: nil,
                        captureProfileID: .automatic,
                        captureCodecLabel: nil,
                        captureFormatLabel: nil
                    )
                }
                return self.currentRecordingConfiguration
            },
            startCameraRecording: { [weak self] takeID, expectedSettings in
                guard let self else { throw CameraCompanionRecordingError.cameraUnavailable }
                return try await self.camera.startRecording(
                    takeID: takeID,
                    expectedSettings: expectedSettings
                )
            },
            stopCameraRecording: { [weak self] in
                guard let self else { throw CameraCompanionRecordingError.cameraUnavailable }
                return try await self.camera.stopRecording()
            },
            existingRecordingURL: { [weak self] takeID in
                self?.camera.existingRecordingURL(takeID: takeID)
            },
            removeRecording: { [weak self] url in
                self?.camera.removeRecording(at: url)
            },
            refreshPendingRecordings: { [weak self] in
                self?.refreshPendingRecordings()
            },
            keepsRecordingsAfterMacImport: { [weak self] in
                self?.keepsRecordingsAfterMacImport ?? false
            },
            importCompletedStatus: { [weak self] in
                guard let self else { return "Sent to Mac" }
                return self.pendingImportLibrary.importCompletedStatus(pendingCount: self.pendingRecordingCount)
            },
            makeTransferManifest: { [weak self] request in
                guard let self else {
                    return RemoteCameraTransferManifest(
                        takeID: request.takeID,
                        recordingID: request.takeID,
                        fileName: request.recordingURL.lastPathComponent,
                        byteCount: request.byteCount,
                        sha256: request.sha256,
                        durationSeconds: request.durationSeconds,
                        resumeOffset: request.resumeOffset,
                        settings: RemoteCameraSettings(),
                        recordingDiagnostics: request.recordingDiagnostics
                    )
                }
                return self.makeTransferManifest(request)
            }
        ))
        runtime.onSnapshotChanged = { [weak self] snapshot in
            self?.applyRecordingSnapshot(snapshot)
        }
        runtime.onStartElapsedTimer = { [weak self] in
            self?.startTimer()
        }
        runtime.onStopElapsedTimer = { [weak self] in
            self?.stopTimer()
        }
        runtime.onResetElapsedSeconds = { [weak self] in
            self?.elapsedSeconds = 0
        }
        return runtime
    }()

    private enum Key {
        static let cameraSettings = "remoteCamera.lastAppliedSettings"
        static let keepsRecordingsAfterMacImport = "remoteCamera.keepsRecordingsAfterMacImport"
        static let framingGuide = "standaloneCamera.framingGuide"
        static let teleprompter = "standaloneCamera.teleprompter"
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Key.cameraSettings),
           let saved = try? JSONDecoder().decode(RemoteCameraSettings.self, from: data) {
            activeSettings = saved
        }
        if let rawGuide = UserDefaults.standard.string(forKey: Key.framingGuide),
           let savedGuide = StandaloneFramingGuide(rawValue: rawGuide) {
            framingGuide = savedGuide
        }
        if let data = UserDefaults.standard.data(forKey: Key.teleprompter),
           let savedPrompt = try? JSONDecoder().decode(StandaloneTeleprompterSettings.self, from: data) {
            teleprompter = savedPrompt
        }
        keepsRecordingsAfterMacImport = UserDefaults.standard.bool(forKey: Key.keepsRecordingsAfterMacImport)
    }

    func start() async {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tellMacGoingToSleep() }
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        automaticRotation.onOrientationChanged = { [weak self] in
            self?.scheduleAutomaticRotationUpdate()
        }
        automaticRotation.start()
        camera.onLevelRotationChanged = { [weak self] in
            self?.scheduleAutomaticRotationUpdate()
        }
        refreshDeviceState()
        camera.onMonitorFrame = { [weak self] data, width, height in
            Task { @MainActor in
                guard self?.isPairedWithMac == true else { return }
                self?.sendMonitorFrame(jpegData: data, width: width, height: height)
            }
        }
        camera.onMonitorVideoFrame = { [weak self] frame in
            Task { @MainActor in
                guard self?.isPairedWithMac == true else { return }
                self?.sendMonitorVideoFrame(frame)
            }
        }
        camera.onMonitorFrameDropped = { [weak self] in
            Task { @MainActor in
                self?.monitorPreviewPipeline.recordCaptureDroppedFrame()
            }
        }
        camera.onRecordingFinishedUnexpectedly = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if self.isStandaloneRecording {
                    self.handleUnexpectedStandaloneFinish(result)
                } else {
                    self.recordingRuntime.handleUnexpectedRecordingFinish(result)
                }
            }
        }
        camera.onCaptureWarningChanged = { [weak self] _ in
            self?.sendTelemetry()
        }
        camera.onSystemPressureChanged = { [weak self] in
            self?.refreshEnergyPolicy()
        }
        camera.setMonitorPreviewDeliverySuspended(!isPairedWithMac)
        refreshPendingRecordings()
        hasStarted = true
        #if targetEnvironment(simulator)
        let isDemoScene = ProcessInfo.processInfo.arguments.contains("-blitzDemoScene")
        if !isDemoScene {
            connectionSession.start()
        }
        #else
        connectionSession.start()
        #endif
        statusMessage = pendingRecordingCount > 0
            ? pendingImportLibrary.pendingImportStatus(pendingCount: pendingRecordingCount)
            : "Ready"
        refreshEnergyPolicy()
        await bootstrapDemoStateIfNeeded()
        if UserDefaults.standard.bool(forKey: "onboarding.completed") {
            await activateStandaloneCameraIfNeeded()
        }
    }

    func setSceneActive(_ active: Bool) {
        let becameActive = active && !isSceneActive
        isSceneActive = active
        if active {
            let wasAsleep = isAsleep
            isAsleep = false
            sleepEpoch += 1
            endSleepBackgroundTask()
            let needsRestart = wasAsleep
                || !connectionSession.isAdvertising
                || (becameActive && !isPairedWithMac && !isTakeInProgress)
            if hasStarted && needsRestart {
                connectionSession.retry()
            }
            if hasStarted, isCameraTabActive, !isTakeInProgress, UserDefaults.standard.bool(forKey: "onboarding.completed") {
                Task { await activateStandaloneCameraIfNeeded() }
            }
        }
        refreshEnergyPolicy()
        refreshPreviewHealthHeartbeat()
    }

    /// Lets the Mac say "iPhone locked" instead of guessing. iOS gives a moment of background time to send it.
    func tellMacGoingToSleep() {
        // A clip on its way to the Mac keeps the connection for as long as iOS allows.
        guard activeTransferProgress == nil else { return }
        isAsleep = true
        sleepEpoch += 1
        let epoch = sleepEpoch
        guard isPairedWithMac else {
            recordingRuntime.stopTransferChannel()
            connectionSession.goDark()
            return
        }
        endSleepBackgroundTask()
        sleepBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Tell Mac") { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishGoingToSleep(for: epoch)
            }
        }
        connectionSession.send(.goingToSleep) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finishGoingToSleep(for: epoch)
            }
        }
    }

    private func finishGoingToSleep(for epoch: Int) {
        if isAsleep, sleepEpoch == epoch {
            recordingRuntime.stopTransferChannel()
            connectionSession.goDark()
        }
        endSleepBackgroundTask()
    }

    private func endSleepBackgroundTask() {
        guard sleepBackgroundTaskID != .invalid else { return }
        let id = sleepBackgroundTaskID
        sleepBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    func setKeepsDeviceAwake(_ enabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = enabled
        if enabled {
            startKeepAwakeHeartbeat()
        } else {
            keepAwakeTimer?.invalidate()
            keepAwakeTimer = nil
        }
    }

    private var energyPolicy: CameraCompanionEnergyPolicy {
        CameraCompanionEnergyPolicy(
            isSceneActive: isSceneActive,
            isPairedWithMac: isPairedWithMac,
            isCameraRecording: camera.isRecording || isStandaloneRecording,
            recordingPhase: recordingPhase,
            isCameraTabActive: isCameraTabActive,
            isTeleprompterScrolling: isTeleprompterScrolling,
            isCameraWarm: camera.isWarm,
            isScreenInUse: activeSettings.lens == .frontWide || studioHUD?.teleprompterText?.isEmpty == false
                || (teleprompter.isEnabled && !teleprompter.trimmedText.isEmpty)
        )
    }

    private static let dimmedBrightness: CGFloat = 0.25

    private func setDimsScreen(_ dims: Bool) {
        guard let screen = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.screen }).first else {
            return
        }
        if dims, brightnessBeforeDimming == nil, screen.brightness > Self.dimmedBrightness {
            brightnessBeforeDimming = screen.brightness
            screen.brightness = Self.dimmedBrightness
        } else if !dims, let previous = brightnessBeforeDimming {
            brightnessBeforeDimming = nil
            screen.brightness = previous
        }
    }

    private func refreshEnergyPolicy() {
        let policy = energyPolicy
        setKeepsDeviceAwake(policy.keepsDeviceAwake)
        setDimsScreen(policy.dimsScreen)
        if policy.shouldSuspendCameraSession {
            Task { @MainActor in
                await suspendCameraSessionIfIdle()
            }
        }
    }

    private func suspendCameraSessionIfIdle() async {
        guard energyPolicy.shouldSuspendCameraSession else { return }
        await camera.stopSessionIfIdle()
    }

    private func startKeepAwakeHeartbeat() {
        guard keepAwakeTimer == nil else { return }
        keepAwakeTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
    }

    private func refreshPreviewHealthHeartbeat() {
        guard isPairedWithMac, isSceneActive else {
            stopPreviewHealthHeartbeat()
            return
        }
        startPreviewHealthHeartbeat()
    }

    private func startPreviewHealthHeartbeat() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-blitzDemoScene") {
            return
        }
        #endif
        guard previewHealthTimer == nil else { return }
        previewHealthTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.connectionSession.expireSilentMac()
                self?.monitorPreviewPipeline.refreshHealth()
            }
        }
    }

    private func stopPreviewHealthHeartbeat() {
        previewHealthTimer?.invalidate()
        previewHealthTimer = nil
        lastTelemeteredPreviewHealthState = nil
    }

    func stopFromPhone() {
        if isStandaloneRecording {
            Task { await stopStandaloneRecording() }
            return
        }
        recordingRuntime.stopFromPhone()
    }

    func markMomentFromPhone() {
        if isStandaloneRecording {
            markStandaloneMoment()
            return
        }
        guard isPairedWithMac else { return }
        send(.studioAction(.markMoment))
    }

    func togglePauseFromPhone() {
        if isStandaloneRecording {
            toggleStandalonePause()
            return
        }
        guard isPairedWithMac else { return }
        send(.studioAction(.togglePause))
    }

    func retryPendingImport(_ recording: CameraPendingRecording) {
        switch pendingImportLibrary.retryRequest(for: recording, isPairedWithMac: isPairedWithMac) {
        case .success(let request):
            recordingRuntime.retryPendingImport(
                takeID: request.takeID,
                recordingURL: request.recordingURL,
                fileName: request.fileName
            )
        case .failure(let message):
            statusMessage = message
        }
    }

    func deletePendingRecording(_ recording: CameraPendingRecording) {
        let result = pendingImportLibrary.delete(recording, activeRecordingURL: activeRecordingURL)
        applyPendingImportSnapshot(result.snapshot)
        refreshDeviceState()
        statusMessage = result.statusMessage
        sendTelemetry()
    }

    func deleteAllPendingRecordings() {
        let result = pendingImportLibrary.deleteAll(activeRecordingURL: activeRecordingURL)
        applyPendingImportSnapshot(result.snapshot)
        refreshDeviceState()
        statusMessage = result.statusMessage
        sendTelemetry()
    }

    func approvePendingMac() {
        connectionSession.approvePendingMac()
    }

    func pairPendingMacWithCode() {
        connectionSession.pairPendingMacWithCode()
    }

    func declinePendingMac() {
        connectionSession.declinePendingMac()
    }

    func retryConnection() {
        cancelActiveTransfer(reason: "Retrying connection.", notifyMac: false)
        connectionSession.retry()
    }

    func refreshDeviceState() {
        let thermalState = ProcessInfo.processInfo.thermalState
        thermalStateLabel = CameraDeviceStatus.phoneHeatLabel(for: thermalState)

        if let freeBytes = CameraDeviceStatus.freeStorageBytes() {
            freeStorageLabel = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        }
    }

    func refreshPendingRecordings() {
        applyPendingImportSnapshot(pendingImportLibrary.refresh())
    }

    private func applyPendingImportSnapshot(_ snapshot: CameraPendingImportSnapshot) {
        pendingRecordings = snapshot.recordings
        pendingRecordingCount = snapshot.count
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.recordingPhase == .recording else { return }
                let duration = self.camera.movieOutput.recordedDuration.seconds
                if duration.isFinite, duration >= 0 {
                    self.elapsedSeconds = Int(duration)
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func applyConnectionSnapshot(_ snapshot: CompanionConnectionSnapshot) {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-blitzDemoScene") {
            return
        }
        #endif
        connectionState = snapshot.connectionState
        pairedMacName = snapshot.pairedMacName
        if !snapshot.isPairedWithMac,
           pendingRecordingCount > 0,
           snapshot.statusMessage == "Waiting for Mac" {
            statusMessage = pendingImportLibrary.pendingImportStatus(pendingCount: pendingRecordingCount)
        } else {
            statusMessage = snapshot.statusMessage
        }
        listeningPortLabel = snapshot.listeningPortLabel
        pairingCode = snapshot.pairingCode
        pairingStep = snapshot.pairingStep
        let wasPaired = isPairedWithMac
        isPairedWithMac = snapshot.isPairedWithMac
        if wasPaired != isPairedWithMac {
            monitorPreviewPipeline.reset()
            camera.setMonitorPreviewDeliverySuspended(!isPairedWithMac)
            if isPairedWithMac {
                camera.resetMonitorPreviewEncoder()
            }
        }
        refreshEnergyPolicy()
        refreshPreviewHealthHeartbeat()
    }

    private func applyRecordingSnapshot(_ snapshot: CameraCompanionRecordingSnapshot) {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-blitzDemoScene") {
            return
        }
        #endif
        recordingPhase = snapshot.phase
        if recordingPhase != .recording {
            recordingPaused = false
        }
        activeRecordingURL = snapshot.activeRecordingURL
        activeTransferProgress = snapshot.activeTransferProgress
        monitorPreviewPipeline.setTransferActive(snapshot.activeTransferProgress != nil)
        updateTransferProgressLabel()
        statusMessage = snapshot.statusMessage
    }

    private func handle(_ command: RemoteCameraCommand) {
        switch command {
        case .hello, .pair:
            break
        case .requestCapabilities:
            guard isCommandAllowed() else { return }
            enqueueSettingsApplication {
                if await self.ensureCameraActiveForMac() {
                    self.sendCapabilities()
                } else {
                    self.send(.failed(takeID: nil, reason: "Camera details not available"))
                }
            }
        case .applySettings(let settings):
            guard isCommandAllowed() else { return }
            enqueueSettingsApplication {
                await self.applyRemoteSettings(settings)
                self.sendTelemetry()
            }
        case .monitorHeartbeat(let recovery):
            guard let recovery, isPairedWithMac, isSceneActive, activeTransferProgress == nil else { return }
            monitorPreviewPipeline.reset()
            camera.resetMonitorPreviewEncoder()
            camera.requestMonitorPreviewKeyFrame()
            if recovery == .restartPreview, !isTakeInProgress {
                enqueueSettingsApplication {
                    guard self.isPairedWithMac, self.isSceneActive, !self.isTakeInProgress,
                          self.activeTransferProgress == nil, !self.camera.captureSettingsAreLockedForRecording,
                          !self.camera.session.isInterrupted else { return }
                    await self.camera.stopSessionIfIdle()
                    if await self.ensureCameraActiveForMac() {
                        await self.verifyCameraSettings()
                        self.sendCapabilities()
                    }
                    self.sendTelemetry()
                }
            }
        case .updateStudioHUD(let hud):
            guard isCommandAllowed() else { return }
            if recordingPhase == .recording, hud.isRecording, recordingPaused != hud.isPaused {
                recordingPaused = hud.isPaused
                camera.setRecordingPaused(hud.isPaused)
            }
            studioHUD = hud
            camera.setHighQualityMonitorPreferred(hud.highQualityMonitor)
        case .prepare, .start, .stop, .requestTransfer:
            guard isCommandAllowed() else { return }
            if isStandaloneRecording {
                send(.failed(takeID: nil, reason: "iPhone is currently recording a standalone take."))
                return
            }
            recordingRuntime.handle(command)
        case .transferAck, .cancel:
            recordingRuntime.handle(command)
        }
    }

    private func isCommandAllowed() -> Bool {
        guard isPairedWithMac else {
            statusMessage = "Connect to BlitzRecorder before using camera controls."
            send(.failed(takeID: nil, reason: "Remote iPhone Camera is not paired."))
            return false
        }
        return true
    }

    private func completePairing(status: String) {
        enqueueSettingsApplication {
            if await self.ensureCameraActiveForMac() {
                await self.verifyCameraSettings()
                self.statusMessage = self.verificationWarning ?? status
                self.sendCapabilities()
            }
            self.sendTelemetry()
        }
    }

    private func verifyCameraSettings() async {
        guard !isTakeInProgress, !camera.captureSettingsAreLockedForRecording else { return }
        verificationWarning = nil
        if await camera.hardwareMismatch(activeSettings) != nil {
            guard isPairedWithMac, !isTakeInProgress, !camera.captureSettingsAreLockedForRecording else { return }
            activeSettings = await camera.apply(settings: activeSettings)
            verificationWarning = await camera.hardwareMismatch(activeSettings)
            camera.requestMonitorPreviewKeyFrame()
        }
    }

    private func applyRemoteSettings(_ settings: RemoteCameraSettings) async {
        guard await ensureCameraActiveForMac() else {
            send(.failed(takeID: nil, reason: "Camera not available."))
            sendTelemetry()
            return
        }
        activeSettings = await camera.apply(settings: settings)
        if activeSettings.usesAutomaticRotation {
            await applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: false)
        } else {
            automaticRotation.setWarning(nil)
        }
        if let capabilities = camera.capabilities {
            availableLenses = capabilities.supportedLenses.isEmpty ? availableLenses : capabilities.supportedLenses
        }
        await verifyCameraSettings()
        camera.requestMonitorPreviewKeyFrame()
        sendCapabilities()
        sendTelemetry()
        statusMessage = verificationWarning ?? "Camera updated"
    }

    private func sendCapabilities() {
        if let capabilities = camera.capabilities {
            send(.capabilities(capabilities))
        }
    }

    @discardableResult
    func ensureCameraActiveForMac() async -> Bool {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        cameraAuthorizationDenied = (authStatus == .denied || authStatus == .restricted)
        if camera.isPreviewRunning, camera.capabilities != nil {
            refreshAvailableLenses()
            return true
        }
        guard !camera.captureSettingsAreLockedForRecording else { return false }
        statusMessage = "Getting camera ready"
        await camera.configure(lens: activeSettings.lens)
        let postAuth = AVCaptureDevice.authorizationStatus(for: .video)
        cameraAuthorizationDenied = (postAuth == .denied || postAuth == .restricted)
        refreshAvailableLenses()
        if camera.isPreviewRunning, camera.capabilities != nil {
            activeSettings = await camera.apply(settings: activeSettings)
            if activeSettings.usesAutomaticRotation {
                await applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: false)
            }
            if isPairedWithMac {
                camera.requestMonitorPreviewKeyFrame()
            }
            return true
        }
        statusMessage = camera.statusMessage
        return false
    }

    func refreshAvailableLenses() {
        guard let capabilities = camera.capabilities else { return }
        availableLenses = capabilities.supportedLenses.isEmpty ? [.wide] : capabilities.supportedLenses
        if !availableLenses.contains(activeSettings.lens), let firstLens = availableLenses.first {
            activeSettings.lens = firstLens
        }
    }

    func enqueueSettingsApplication(_ operation: @escaping @MainActor () async -> Void) {
        let previousSettingsApplyTask = settingsApplyTask
        settingsApplyTask = Task {
            await previousSettingsApplyTask?.value
            await operation()
        }
    }

    private func scheduleAutomaticRotationUpdate() {
        guard activeSettings.usesAutomaticRotation else { return }
        guard recordingPhase == .idle || recordingPhase == .preparing || recordingPhase == .pendingImport else { return }
        enqueueSettingsApplication {
            await self.applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: true)
        }
    }

    func applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: Bool) async {
        guard activeSettings.usesAutomaticRotation else {
            if automaticRotation.setWarning(nil), sendTelemetryWhenChanged {
                sendTelemetry()
            }
            return
        }
        guard let rotationDegrees = camera.levelRotationDegrees
                ?? CameraAutomaticRotationMonitor.currentDeviceRotationDegrees() else {
            if automaticRotation.setWarning("Auto orientation needs the iPhone upright"), sendTelemetryWhenChanged {
                sendTelemetry()
            }
            return
        }

        let didChangeWarning = automaticRotation.setWarning(nil)
        guard activeSettings.rotationDegrees != rotationDegrees else {
            if sendTelemetryWhenChanged, didChangeWarning {
                sendTelemetry()
            }
            return
        }

        activeSettings.rotationDegrees = rotationDegrees
        if camera.isPreviewRunning {
            activeSettings.rotationDegrees = await camera.setRotationDegrees(rotationDegrees)
        }
        if sendTelemetryWhenChanged {
            sendTelemetry()
        }
    }

    private var currentCaptureWarning: String? {
        if let captureWarning = camera.captureWarning, !captureWarning.isEmpty {
            return captureWarning
        }
        return automaticRotation.warning
    }

    func focusCinematic(at focusPoint: CameraPreviewFocusPoint, lockFocus: Bool) {
        Task { @MainActor in
            let didApply = await camera.focusCinematic(at: focusPoint, lockFocus: lockFocus)
            if didApply {
                sendTelemetry()
            }
        }
    }

    private func sendTelemetry() {
        lastTelemetrySentAt = Date()
        refreshDeviceState()
        let batteryLevel = UIDevice.current.batteryLevel >= 0 ? Double(UIDevice.current.batteryLevel) : nil
        send(.telemetry(RemoteCameraTelemetry(
            phase: recordingPhase,
            elapsedSeconds: Double(elapsedSeconds),
            batteryLevel: batteryLevel,
            thermalState: thermalStateLabel,
            storageFreeBytes: CameraDeviceStatus.freeStorageBytes(),
            activeSettings: activeSettings,
            transferProgress: activeTransferProgress,
            previewHealth: monitorPreviewPipeline.health,
            captureWarning: verificationWarning ?? currentCaptureWarning
        )))
    }

    private func send(_ event: RemoteCameraEvent) {
        connectionSession.send(event)
    }

    private func sendMonitorFrame(jpegData: Data, width: Int, height: Int) {
        monitorPreviewPipeline.sendJPEGFrame(data: jpegData, width: width, height: height) { [weak self] event, completion in
            self?.connectionSession.send(event, completion: completion) ?? false
        }
    }

    private func sendMonitorVideoFrame(_ frame: RemoteCameraMonitorVideoFrame) {
        monitorPreviewPipeline.sendVideoFrame(frame) { [weak self] event, completion in
            self?.connectionSession.send(event, completion: completion) ?? false
        }
    }

    private func cancelActiveTransfer(reason: String, notifyMac: Bool = true) {
        recordingRuntime.cancelActiveTransfer(reason: reason, notifyMac: notifyMac)
    }

    private func updateTransferProgressLabel() {
        guard let activeTransferProgress else {
            transferProgressLabel = "Ready"
            return
        }
        if activeTransferProgress.fraction >= 0.995 {
            transferProgressLabel = "Finishing"
        } else {
            let percent = min(99, max(0, Int((activeTransferProgress.fraction * 100).rounded(.down))))
            transferProgressLabel = "\(percent)%"
        }
    }

    /// Also a heartbeat: the Mac treats an iPhone that has been silent for a few seconds as gone.
    private func sendPreviewHealthTelemetryIfNeeded(_ health: RemoteCameraPreviewHealth) {
        let state = CameraPreviewHealthTelemetryState(health: health)
        let isHeartbeatDue = Date().timeIntervalSince(lastTelemetrySentAt) >= 2
        guard state != lastTelemeteredPreviewHealthState || isHeartbeatDue else { return }
        lastTelemeteredPreviewHealthState = state
        sendTelemetry()
    }

    private func makeTransferManifest(_ request: CameraCompanionTransferManifestRequest) -> RemoteCameraTransferManifest {
        var request = request
        if let captureWarning = currentCaptureWarning {
            var recordingDiagnostics = request.recordingDiagnostics ?? RemoteCameraRecordingDiagnostics()
            recordingDiagnostics.captureWarning = RemoteCameraRecordingWarningAccumulator.mergedWarning(
                recordingDiagnostics.captureWarning,
                captureWarning
            )
            request.recordingDiagnostics = recordingDiagnostics
        }
        return request.manifest(defaults: currentRecordingConfiguration)
    }

    private var currentRecordingConfiguration: CameraCompanionRecordingConfigurationSnapshot {
        CameraCompanionRecordingConfigurationSnapshot(
            settings: activeSettings,
            format: currentFormat(),
            captureProfileID: camera.captureProfileID,
            captureCodecLabel: camera.captureCodecLabel,
            captureFormatLabel: camera.captureFormatLabel
        )
    }

    private func currentFormat() -> RemoteCameraFormat? {
        guard let capabilities = camera.capabilities else { return nil }
        if let formatID = activeSettings.formatID,
           let format = capabilities.supportedFormats.first(where: { $0.id == formatID }) {
            return format
        }
        return capabilities.supportedFormats.first
    }
}
