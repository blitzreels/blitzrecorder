import AppKit
import CoreImage

/// Live: the studio scene goes out as BlitzRecorder Camera, also with the window hidden and without a take.
@MainActor
final class LiveOutputSession {
    let identity: VirtualCameraIdentity
    let output: LiveProgramOutput
    let installer = VirtualCameraInstaller()
    private var settingsTimer: Timer?
    private let publicationQueue = DispatchQueue(label: "dev.blitzreels.camera.publication")
    private var publicationTimer: DispatchSourceTimer?
    private var openedApprovalSettings = false

    init(identity: VirtualCameraIdentity) {
        self.identity = identity
        output = LiveProgramOutput(identity: identity)
    }

    /// Scene switches reach the camera within a frame or two of the change.
    func followSettings(_ state: @escaping @MainActor () -> (settings: RecordingSettings, sceneLibrary: SceneLibrary)) {
        stopFollowingSettings()
        let pulse = DispatchSource.makeTimerSource(queue: publicationQueue)
        pulse.schedule(deadline: .now(), repeating: .seconds(1))
        pulse.setEventHandler { [identity] in identity.signalLive(true) }
        publicationTimer = pulse
        pulse.resume()
        let output = output
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { _ in
            MainActor.assumeIsolated {
                let current = state()
                output.update(settings: current.settings, sceneLibrary: current.sceneLibrary)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        settingsTimer = timer
    }

    func stopFollowingSettings() {
        settingsTimer?.invalidate()
        settingsTimer = nil
        if let publicationTimer {
            publicationTimer.cancel()
            self.publicationTimer = nil
            publicationQueue.sync { identity.signalLive(false) }
        }
    }

    func openApprovalSettingsOnce() {
        guard !openedApprovalSettings,
              let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        openedApprovalSettings = true
        NSWorkspace.shared.open(url)
    }
}

extension MainWindowController {
    var isLiveOutputOn: Bool { viewModel.isLiveOutputOn }

    func configureLiveOutput() {
        guard let identity = VirtualCameraIdentity.embedded(in: .main) else { return }
        let session = LiveOutputSession(identity: identity)
        liveOutput = session
        viewModel.canGoLive = true
        viewModel.onLiveOutputToggled = { [weak self] isOn in
            self?.applyLiveOutput(isOn)
        }
        session.installer.onStatusChange = { [weak self] status in
            self?.showVirtualCameraStatus(status)
        }
        session.output.onConnectionChange = { [weak self] connected in
            guard let self, self.isLiveOutputOn else { return }
            if self.liveOutput?.installer.status == .restartRequired { return }
            if connected {
                self.viewModel.liveOutputNotice = nil
            } else if self.liveOutput?.installer.status == .installed {
                self.viewModel.liveOutputNotice = "Waiting for BlitzRecorder Camera"
            }
        }
    }

    private func applyLiveOutput(_ isOn: Bool) {
        guard let session = liveOutput else { return }
        defer { syncSceneHotKeys() }
        coordinator.keepsCameraFramesForLiveOutput = isOn
        coordinator.setCameraPopoutPreviewEnabled(coordinator.cameraPreviewNeedsEveryFrame)
        if isOn {
            let output = session.output
            previewStage.screenPreview.onLivePicture = { output.note(.init(source: .screen, image: $0)) }
            previewStage.cameraPreview.onLivePicture = { output.note(.init(source: .camera, image: $0)) }
            previewStage.secondCameraPreview.onLivePicture = { output.note(.init(source: .secondCamera, image: $0)) }
            output.start(settings: coordinator.settings, sceneLibrary: coordinator.sceneLibrary)
            session.followSettings { [weak self] in
                (self?.coordinator.settings ?? RecordingSettings(), self?.coordinator.sceneLibrary ?? SceneLibrary.defaultLibrary())
            }
            viewModel.liveOutputNotice = "Starting BlitzRecorder Camera"
            session.installer.activate(session.identity)
            if coordinator.state == .idle {
                syncIdleCaptureResources(for: viewModel.studioMode)
                restartCameraPreview()
            }
            liveStatusItem.show(liveStatusActions)
        } else {
            liveStatusItem.hide()
            previewStage.screenPreview.onLivePicture = nil
            previewStage.cameraPreview.onLivePicture = nil
            previewStage.secondCameraPreview.onLivePicture = nil
            session.stopFollowingSettings()
            session.output.stop()
            if coordinator.state == .idle {
                if NSApp.isActive, window?.isVisible == true {
                    syncIdleCaptureResources(for: viewModel.studioMode)
                } else {
                    suspendIdleCaptureResources()
                }
            }
        }
    }

    /// Control-Option-1 to 9 work from any app while Live is on or a take records.
    func syncSceneHotKeys() {
        let recording = coordinator.state == .recording || coordinator.state == .paused
        if isLiveOutputOn || recording {
            sceneHotKeys.activate { [weak self] index in
                self?.selectSceneFromAnywhere(index: index)
            }
        } else {
            sceneHotKeys.deactivate()
        }
    }

    private func selectSceneFromAnywhere(index: Int) {
        let scenes = viewModel.currentScenes
        guard scenes.indices.contains(index), viewModel.canSwitchScene else { return }
        viewModel.selectScene(scenes[index].id)
    }

    private var liveStatusActions: LiveStatusItem.Actions {
        .init(
            scenes: { [weak self] in
                guard let self else { return [] }
                return self.viewModel.currentScenes.map {
                    .init(id: $0.id, title: self.viewModel.sceneLabel($0), isSelected: $0.id == self.viewModel.selectedSceneID)
                }
            },
            select: { [weak self] id in
                guard let self, self.viewModel.canSwitchScene else { return }
                self.viewModel.selectScene(id)
            },
            stopLive: { [weak self] in self?.viewModel.setLiveOutputOn(false) },
            showWindow: { (NSApp.delegate as? AppDelegate)?.presentMainWindow() }
        )
    }

    private func showVirtualCameraStatus(_ status: VirtualCameraInstaller.Status) {
        guard isLiveOutputOn else { return }
        switch status {
        case .notRequested, .installing:
            viewModel.liveOutputNotice = "Installing BlitzRecorder Camera"
        case .needsApproval:
            viewModel.liveOutputNotice = "Allow BlitzRecorder Camera in System Settings > Login Items & Extensions"
            liveOutput?.openApprovalSettingsOnce()
        case .restartRequired:
            viewModel.liveOutputNotice = "Restart your Mac to finish updating BlitzRecorder Camera."
        case .installed:
            if viewModel.liveOutputNotice?.hasPrefix("Allow") == true
                || viewModel.liveOutputNotice?.hasPrefix("Installing") == true {
                viewModel.liveOutputNotice = "Starting BlitzRecorder Camera"
            }
        case .failed(let message):
            viewModel.liveOutputNotice = message
        }
    }
}
