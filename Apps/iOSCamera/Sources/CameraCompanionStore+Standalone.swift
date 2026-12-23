@preconcurrency import AVFoundation
import BlitzRecorderCore
import Foundation

extension CameraCompanionStore {
    var activeResolutionPreset: StandaloneResolutionPreset {
        guard let formatID = activeSettings.formatID else { return .uhd4K }
        let sides = formatID.split(separator: "x").compactMap { Int($0) }
        if let shortSide = sides.min(), shortSide < 2160 {
            return .hd1080
        }
        return .uhd4K
    }

    var supportedStandaloneFrameRates: [Int] {
        guard let capabilities = camera.capabilities else { return [24, 30, 60] }
        let rates = Set(capabilities.supportedFormats.flatMap(\.frameRates))
        let common = [24, 30, 60].filter { rates.contains($0) }
        return common.isEmpty ? [30] : common
    }

    var supportsTorchOnCurrentLens: Bool {
        camera.capabilities?.supportsTorch ?? false
    }

    var supportedStandaloneProfiles: [RemoteCameraCaptureProfileID] {
        guard let profiles = camera.capabilities?.supportedCaptureProfiles.filter(\.isAvailable).map(\.id),
              !profiles.isEmpty else {
            return [.automatic]
        }
        return profiles
    }

    var supportsAppleLogOnCurrentLens: Bool {
        guard let formats = camera.capabilities?.supportedFormats else { return false }
        return formats.contains { $0.colorModes.contains(.appleLog) || $0.colorModes.contains(.appleLog2) }
    }

    func setCameraTabVisible(_ visible: Bool) {
        isCameraTabActive = visible
        if visible {
            Task { await activateStandaloneCameraIfNeeded() }
        }
    }

    func activateStandaloneCameraIfNeeded() async {
        guard !isTakeInProgress else { return }
        _ = await ensureCameraActiveForMac()
        if !isPairedWithMac {
            camera.setMonitorPreviewDeliverySuspended(true)
        }
        #if targetEnvironment(simulator)
        if availableLenses.count <= 1 {
            availableLenses = [.ultraWide, .wide, .telephoto, .frontWide]
        }
        if activeSettings.formatID == nil {
            activeSettings.formatID = "3840x2160"
        }
        #endif
    }

    func selectStandaloneLens(_ lens: RemoteCameraLens) {
        guard !isTakeInProgress else { return }
        var next = activeSettings
        next.lens = lens
        next.torchEnabled = false
        applyStandaloneSettings(next)
    }

    func flipFrontRearLens() {
        let target: RemoteCameraLens
        if activeSettings.lens == .frontWide {
            target = availableLenses.first(where: { $0 != .frontWide }) ?? .wide
        } else if availableLenses.contains(.frontWide) {
            target = .frontWide
        } else {
            target = activeSettings.lens
        }
        selectStandaloneLens(target)
    }

    func selectStandaloneResolution(_ preset: StandaloneResolutionPreset) {
        guard !isTakeInProgress else { return }
        var next = activeSettings
        if let formats = camera.capabilities?.supportedFormats, !formats.isEmpty {
            let matching = formats.filter { format in
                let shortSide = min(format.width, format.height)
                switch preset {
                case .uhd4K: return shortSide >= 2160
                case .hd1080: return shortSide >= 1080 && shortSide < 2160
                }
            }
            let chosen = matching.first(where: { $0.frameRates.contains(next.frameRate) })
                ?? matching.first
                ?? formats.first
            next.formatID = chosen?.id
            if let chosen, !chosen.frameRates.contains(next.frameRate) {
                next.frameRate = chosen.frameRates.contains(30) ? 30 : (chosen.frameRates.last ?? 30)
            }
        } else {
            next.formatID = preset == .uhd4K ? "3840x2160" : "1920x1080"
        }
        applyStandaloneSettings(next)
    }

    func selectStandaloneFrameRate(_ frameRate: Int) {
        guard !isTakeInProgress else { return }
        var next = activeSettings
        next.frameRate = frameRate
        applyStandaloneSettings(next)
    }

    func selectStandaloneCaptureProfile(_ profile: RemoteCameraCaptureProfileID) {
        guard !isTakeInProgress else { return }
        var next = activeSettings
        next.captureProfileID = profile
        applyStandaloneSettings(next)
    }

    func toggleStandaloneAppleLog() {
        guard !isTakeInProgress else { return }
        var next = activeSettings
        if next.colorMode == .standard {
            let formats = camera.capabilities?.supportedFormats ?? []
            if formats.contains(where: { $0.colorModes.contains(.appleLog2) }) {
                next.colorMode = .appleLog2
            } else {
                next.colorMode = .appleLog
            }
        } else {
            next.colorMode = .standard
        }
        applyStandaloneSettings(next)
    }

    func toggleStandaloneTorch() {
        let target = !activeSettings.torchEnabled
        Task { @MainActor in
            let enabled = await camera.setTorchEnabled(target)
            activeSettings.torchEnabled = enabled
        }
    }

    private func applyStandaloneSettings(_ settings: RemoteCameraSettings) {
        activeSettings = settings
        enqueueSettingsApplication {
            guard await self.ensureCameraActiveForMac() else { return }
            self.activeSettings = await self.camera.apply(settings: settings)
            if self.activeSettings.usesAutomaticRotation {
                await self.applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: false)
            }
            if !self.isPairedWithMac {
                self.camera.setMonitorPreviewDeliverySuspended(true)
            }
            self.refreshAvailableLenses()
        }
    }

    func startStandaloneRecording() async {
        guard !isTakeInProgress else { return }
        standaloneStatusBanner = nil
        lastSavedStandaloneClip = nil
        standaloneMarkedMoments = []
        standaloneElapsedSeconds = 0
        isStandalonePaused = false
        let takeID = UUID()
        standaloneTakeID = takeID

        #if targetEnvironment(simulator)
        if AVCaptureDevice.default(for: .video) == nil {
            isStandaloneRecording = true
            if teleprompter.isEnabled, !teleprompter.trimmedText.isEmpty, teleprompter.autoScrollOnRecord {
                teleprompterResetToken += 1
                isTeleprompterScrolling = true
            }
            startStandaloneTimer()
            return
        }
        #endif

        guard await ensureCameraActiveForMac() else {
            standaloneStatusBanner = cameraAuthorizationDenied
                ? "Allow Camera access in Settings to record video."
                : camera.statusMessage
            standaloneTakeID = nil
            return
        }
        activeSettings = await camera.apply(settings: activeSettings)
        if activeSettings.usesAutomaticRotation {
            await applyAutomaticRotationIfNeeded(sendTelemetryWhenChanged: false)
        }
        await camera.waitForCaptureReadiness(timeoutSeconds: 0.6)

        do {
            let startResult = try await camera.startRecording(takeID: takeID, expectedSettings: activeSettings)
            activeRecordingURL = startResult.url
            isStandaloneRecording = true
            if teleprompter.isEnabled, !teleprompter.trimmedText.isEmpty, teleprompter.autoScrollOnRecord {
                teleprompterResetToken += 1
                isTeleprompterScrolling = true
            }
            startStandaloneTimer()
        } catch {
            standaloneTakeID = nil
            standaloneStatusBanner = error.localizedDescription
        }
    }

    func stopStandaloneRecording() async {
        guard isStandaloneRecording else { return }
        stopStandaloneTimer()
        isTeleprompterScrolling = false
        let takeID = standaloneTakeID ?? UUID()
        let moments = standaloneMarkedMoments
        let elapsed = max(2, standaloneElapsedSeconds)
        let resLabel = activeResolutionPreset.displayName
        let fps = activeSettings.frameRate

        #if targetEnvironment(simulator)
        if AVCaptureDevice.default(for: .video) == nil {
            isStandaloneRecording = false
            isStandalonePaused = false
            standaloneTakeID = nil
            if let clipURL = try? camera.recordingLibrary.recordingURL(takeID: takeID) {
                let is4K = activeResolutionPreset == .uhd4K
                try? await SimulatorSampleClipWriter.writeClip(.init(
                    outputURL: clipURL,
                    durationSeconds: min(25, Double(elapsed)),
                    width: is4K ? 1920 : 1280,
                    height: is4K ? 1080 : 720,
                    frameRate: 24
                ))
                StandaloneClipMetadataStore.write(.init(
                    clipURL: clipURL,
                    metadata: StandaloneClipMetadata(
                        isStandalone: true,
                        markedMomentsSeconds: moments,
                        resolutionLabel: resLabel,
                        frameRate: fps
                    )
                ))
                refreshPendingRecordings()
                refreshDeviceState()
                lastSavedStandaloneClip = pendingRecordings.first(where: { $0.url == clipURL })
                standaloneStatusBanner = "Saved to Clips"
            }
            return
        }
        #endif

        do {
            let result = try await camera.stopRecording()
            isStandaloneRecording = false
            isStandalonePaused = false
            standaloneTakeID = nil
            activeRecordingURL = nil
            StandaloneClipMetadataStore.write(.init(
                clipURL: result.url,
                metadata: StandaloneClipMetadata(
                    isStandalone: true,
                    markedMomentsSeconds: moments,
                    resolutionLabel: resLabel,
                    frameRate: fps
                )
            ))
            refreshPendingRecordings()
            refreshDeviceState()
            lastSavedStandaloneClip = pendingRecordings.first(where: { $0.url == result.url })
            standaloneStatusBanner = "Saved to Clips"
        } catch {
            isStandaloneRecording = false
            isStandalonePaused = false
            standaloneTakeID = nil
            activeRecordingURL = nil
            refreshPendingRecordings()
            standaloneStatusBanner = error.localizedDescription
        }
    }

    func toggleStandalonePause() {
        guard isStandaloneRecording else { return }
        isStandalonePaused.toggle()
        camera.setRecordingPaused(isStandalonePaused)
        if teleprompter.isEnabled, teleprompter.autoScrollOnRecord {
            isTeleprompterScrolling = !isStandalonePaused
        }
    }

    func markStandaloneMoment() {
        guard isStandaloneRecording else { return }
        let timestamp = Double(standaloneElapsedSeconds)
        if standaloneMarkedMoments.last != timestamp {
            standaloneMarkedMoments.append(timestamp)
        }
    }

    func handleUnexpectedStandaloneFinish(_ result: Result<CameraRecordingResult, Error>) {
        stopStandaloneTimer()
        isTeleprompterScrolling = false
        let moments = standaloneMarkedMoments
        let resLabel = activeResolutionPreset.displayName
        let fps = activeSettings.frameRate
        isStandaloneRecording = false
        isStandalonePaused = false
        standaloneTakeID = nil
        activeRecordingURL = nil

        switch result {
        case .success(let recordingResult):
            StandaloneClipMetadataStore.write(.init(
                clipURL: recordingResult.url,
                metadata: StandaloneClipMetadata(
                    isStandalone: true,
                    markedMomentsSeconds: moments,
                    resolutionLabel: resLabel,
                    frameRate: fps
                )
            ))
            refreshPendingRecordings()
            refreshDeviceState()
            lastSavedStandaloneClip = pendingRecordings.first(where: { $0.url == recordingResult.url })
            standaloneStatusBanner = "Recording saved to Clips"
        case .failure(let error):
            refreshPendingRecordings()
            standaloneStatusBanner = error.localizedDescription
        }
    }

    private func startStandaloneTimer() {
        standaloneTimer?.invalidate()
        standaloneTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isStandaloneRecording, !self.isStandalonePaused else { return }
                #if targetEnvironment(simulator)
                if AVCaptureDevice.default(for: .video) == nil {
                    self.standaloneElapsedSeconds += 1
                    return
                }
                #endif
                let duration = self.camera.movieOutput.recordedDuration.seconds
                if duration.isFinite, duration >= 0 {
                    self.standaloneElapsedSeconds = max(self.standaloneElapsedSeconds, Int(duration))
                } else {
                    self.standaloneElapsedSeconds += 1
                }
            }
        }
    }

    private func stopStandaloneTimer() {
        standaloneTimer?.invalidate()
        standaloneTimer = nil
    }

    func bootstrapDemoStateIfNeeded() async {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        guard let flagIndex = args.firstIndex(of: "-blitzDemoScene"),
              flagIndex + 1 < args.count else {
            return
        }
        let scene = args[flagIndex + 1]
        UserDefaults.standard.set(true, forKey: "onboarding.completed")
        availableLenses = [.ultraWide, .wide, .telephoto, .frontWide]
        activeSettings.lens = .wide
        activeSettings.formatID = "3840x2160"
        activeSettings.frameRate = 60

        switch scene {
        case "teleprompter":
            teleprompter.isEnabled = true
            teleprompter.scriptText = StandaloneTeleprompterSettings.sampleScript
            teleprompter.size = .regular
            framingGuide = .vertical9x16
        case "recording":
            teleprompter.isEnabled = true
            teleprompter.scriptText = StandaloneTeleprompterSettings.sampleScript
            teleprompter.size = .regular
            isStandaloneRecording = true
            standaloneElapsedSeconds = 104
            standaloneMarkedMoments = [18, 52, 89]
        case "mac-4k60-live":
            teleprompter.isEnabled = false
            framingGuide = .off
            pairedMacName = "MacBook"
            connectionState = .connected
            isPairedWithMac = true
            standaloneStatusBanner = "Wide · 4K · 60 fps · Lossless Mac sync"
            studioHUD = RemoteCameraStudioHUD(
                isRecording: false,
                isPaused: false,
                micLevel: 0.72,
                isMicMuted: false,
                isMicClipping: false,
                cropRect: nil,
                teleprompterText: nil,
                teleprompterSize: .compact,
                highQualityMonitor: true
            )
        case "mac-approval":
            teleprompter.isEnabled = false
            framingGuide = .off
            isPairedWithMac = false
            pairedMacName = "Virgile’s MacBook Pro"
            connectionState = .pairing
            pairingStep = .approval
            pairingCode = "482910"
        case "mac-recording-prompter":
            teleprompter.isEnabled = false
            framingGuide = .off
            pairedMacName = "MacBook Pro"
            connectionState = .connected
            isPairedWithMac = true
            recordingPhase = .recording
            elapsedSeconds = 104
            studioHUD = RemoteCameraStudioHUD(
                isRecording: true,
                isPaused: false,
                micLevel: 0.76,
                isMicMuted: false,
                isMicClipping: false,
                cropRect: nil,
                teleprompterText: "Full-sensor 4K 60 fps master records on iPhone — then transfers losslessly to BlitzRecorder on Mac.",
                teleprompterSize: .compact,
                highQualityMonitor: true
            )
        case "mac-studio":
            teleprompter.isEnabled = false
            pairedMacName = "MacBook Pro Studio"
            isPairedWithMac = true
            studioHUD = RemoteCameraStudioHUD(
                isRecording: false,
                isPaused: false,
                micLevel: 0.68,
                isMicMuted: false,
                isMicClipping: false,
                cropRect: StandaloneFramingGuide.widescreen16x9.normalizedCropRect(for: CGSize(width: 400, height: 800)),
                teleprompterText: "Synced live from BlitzRecorder Studio on Mac — 4K master records locally on iPhone, then transfers automatically.",
                teleprompterSize: .regular,
                highQualityMonitor: true
            )
        default:
            break
        }

        if args.contains("-blitzReseedClips") {
            deleteAllPendingRecordings()
        }
        await seedSimulatorClipsIfEmpty()
        if scene == "mac-4k60-live" {
            standaloneStatusBanner = "Wide · 4K · 60 fps · Lossless Mac sync"
        }
        #endif
    }

    #if targetEnvironment(simulator)
    private func seedSimulatorClipsIfEmpty() async {
        guard pendingRecordings.isEmpty else { return }
        let samples: [(seconds: Double, res: String, fps: Int, moments: [Double])] = [
            (3.0, "4K", 60, [8, 24, 41]),
            (2.4, "4K · Apple Log", 30, [12, 35]),
            (2.0, "1080p", 60, [])
        ]
        for sample in samples {
            let id = UUID()
            guard let clipURL = try? camera.recordingLibrary.recordingURL(takeID: id) else { continue }
            try? await SimulatorSampleClipWriter.writeClip(.init(
                outputURL: clipURL,
                durationSeconds: sample.seconds,
                width: 1280,
                height: 720,
                frameRate: 30
            ))
            StandaloneClipMetadataStore.write(.init(
                clipURL: clipURL,
                metadata: StandaloneClipMetadata(
                    isStandalone: true,
                    markedMomentsSeconds: sample.moments,
                    resolutionLabel: sample.res,
                    frameRate: sample.fps
                )
            ))
        }
        refreshPendingRecordings()
        refreshDeviceState()
    }
    #endif
}
