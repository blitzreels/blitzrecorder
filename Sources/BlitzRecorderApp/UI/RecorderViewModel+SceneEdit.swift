import Foundation

extension RecorderViewModel {
    func setScenePreset(_ preset: ScenePreset) {
        cancelScreenSplitPreview()
        applySceneMutation(
            RecordingSceneMutation.presetActivation(
                preset,
                isScreenConfigured: isSourceConfigured(.screen),
                hasActiveScreenSourceSelection: coordinator.hasActiveScreenSourceSelection
            )
        ) {
            self.coordinator.applyScenePreset(preset)
        }
    }

    /// The current two-camera scene's tiles, or nil once a camera was moved by hand.
    var sceneTiles: SceneTiles? {
        coordinator.sceneTiles(in: settings)
    }

    var sceneTilesCameraAspectRatio: CGFloat {
        coordinator.studio.cameraAspectRatio()
    }

    func setSceneTiles(_ tiles: SceneTiles) {
        coordinator.applySceneTiles(tiles)
        syncSettingsAfterSceneChange()
    }

    func setCameraContentMode(_ mode: CameraContentMode) {
        coordinator.setCameraContentMode(mode)
        syncSettingsAfterSceneChange()
    }

    func setMirrorsCamera(_ mirrored: Bool) {
        coordinator.setMirrorsCamera(mirrored)
        syncSettings()
    }

    func setScreenContentMode(_ mode: CameraContentMode) {
        coordinator.setScreenContentMode(mode)
        syncSettingsAfterSceneChange()
    }

    func setCameraFramePadding(_ padding: Double) {
        coordinator.setCameraFramePadding(CGFloat(padding))
        syncSettingsAfterSceneChange()
    }

    func setCameraShadowEnabled(_ enabled: Bool) {
        coordinator.setCameraShadowEnabled(enabled)
        syncSettingsAfterSceneChange()
    }

    func setScreenCornerRadius(_ radius: CGFloat) {
        coordinator.setScreenCornerRadius(radius)
        syncSettingsAfterSceneChange()
    }

    func setCameraCornerRadius(_ radius: CGFloat) {
        coordinator.setCameraCornerRadius(radius)
        syncSettingsAfterSceneChange()
    }

    func setScreenShadowEnabled(_ enabled: Bool) {
        coordinator.setScreenShadowEnabled(enabled)
        syncSettingsAfterSceneChange()
    }

    func setCameraInsetAlignment(_ alignment: CameraInsetAlignment) {
        setCameraInset(
            alignment: alignment,
            shape: cameraInsetShape,
            size: CGFloat(cameraInsetSize)
        )
    }

    func setCameraInsetShape(_ shape: CameraInsetShape) {
        setCameraInset(
            alignment: cameraInsetAlignment,
            shape: shape,
            size: CGFloat(cameraInsetSize)
        )
    }

    func setCameraInsetSize(_ size: Double) {
        setCameraInset(
            alignment: cameraInsetAlignment,
            shape: cameraInsetShape,
            size: CGFloat(size)
        )
    }

    func fitScreenToAvailableSlot() {
        coordinator.fitScreenToAvailableSlot()
        syncSettingsAfterSceneChange()
    }

    /// Resets the selected scene and offers Undo for a few seconds, so a reset is never a silent loss.
    func resetSceneLayout() {
        let undo = coordinator.sceneResetUndo()
        coordinator.resetSceneLayout()
        syncSettingsAfterSceneChange()
        guard let sceneID = selectedSceneID, undo != coordinator.sceneResetUndo() else { return }
        let reset = RecentSceneReset(sceneID: sceneID, sceneName: selectedSceneName, undo: undo)
        recentSceneReset = reset
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if self?.recentSceneReset == reset { self?.recentSceneReset = nil }
        }
    }

    func undoSceneReset() {
        guard let reset = recentSceneReset else { return }
        recentSceneReset = nil
        if selectedSceneID != reset.sceneID { selectScene(reset.sceneID) }
        coordinator.restoreScene(reset.undo)
        syncSettingsAfterSceneChange()
    }

    var cameraArrangement: SceneCameraArrangement {
        if cameraPopsOut { return .popOut }
        if cameraFloats { return .floating }
        return .split
    }
    var cameraOnTop: Bool { settings.sceneLayout.cameraOnTop }
    var cameraPopsOut: Bool { settings.sceneLayout.cameraMask == .popout }

    func setCameraArrangement(_ arrangement: SceneCameraArrangement) {
        switch arrangement {
        case .split where settings.layout == .vertical:
            setScreenSplit(.init(
                screenHeight: CGFloat(screenSplitHeight),
                cameraOnTop: cameraOnTop,
                popoutHeadroom: nil
            ))
        case .split:
            coordinator.applyScenePreset(.webcamLeft)
            syncSettingsAfterSceneChange()
        case .floating where cameraFloats:
            setCameraInset(alignment: cameraInsetAlignment, shape: .landscape, size: CGFloat(cameraInsetSize))
        case .floating:
            setCameraInset(
                alignment: cameraOnTop ? .topRight : .bottomRight,
                shape: .landscape,
                size: SceneLayout.defaultCameraInsetSize(for: settings.layout)
            )
        case .popOut:
            setCameraPopsOut(true)
        }
    }

    func setCameraOnTop(_ onTop: Bool) {
        setScreenSplit(.init(screenHeight: CGFloat(screenSplitHeight), cameraOnTop: onTop, popoutHeadroom: nil))
    }

    var cameraPopoutHeadroom: Double { Double(settings.sceneLayout.cameraPopoutHeadroom) }
    var showsCameraPopoutHeadroomControl: Bool { cameraPopsOut && settings.sceneLayout.screenSplitHeight != nil }

    func setCameraPopoutHeadroom(_ headroom: Double) {
        guard showsCameraPopoutHeadroomControl else { return }
        let headroom = CameraPopoutStyle.clampedHeadroom(CGFloat(headroom))
        let pictureHeight = settings.sceneLayout.cameraFrame.standardized.height
        let screenHeight = SceneLayout.clampedScreenSplitHeight(1 - pictureHeight * (1 - headroom))
        setScreenSplit(.init(
            screenHeight: screenHeight,
            cameraOnTop: false,
            popoutHeadroom: (pictureHeight - (1 - screenHeight)) / pictureHeight
        ))
    }

    func setCameraPopsOut(_ popsOut: Bool) {
        if popsOut, settings.removesCameraBackgroundAfterRecording {
            setCameraBackgroundRemovalAfterRecording(false)
        }
        if cameraFloats {
            setCameraInset(
                alignment: popsOut ? cameraInsetAlignment.atBottom : cameraInsetAlignment,
                shape: popsOut ? .popout : .landscape,
                size: CGFloat(cameraInsetSize)
            )
        } else if settings.layout == .vertical {
            setScreenSplit(.init(
                screenHeight: CGFloat(screenSplitHeight),
                cameraOnTop: false,
                popoutHeadroom: popsOut ? settings.sceneLayout.cameraPopoutHeadroom : nil
            ))
        } else if popsOut {
            setCameraInset(
                alignment: .bottomRight,
                shape: .popout,
                size: SceneLayout.defaultCameraInsetSize(for: settings.layout)
            )
        }
    }

    private func setScreenSplit(_ request: SceneLayout.ScreenSplitRequest) {
        canvas.screenSplitPreviewHeight = nil
        coordinator.setScreenSplit(request)
        syncSettingsAfterSceneChange()
    }

    func setCameraInset(
        alignment: CameraInsetAlignment,
        shape: CameraInsetShape,
        size: CGFloat
    ) {
        applySceneMutation(
            RecordingSceneMutation.screenSourceActivation(
                isScreenConfigured: isSourceConfigured(.screen),
                hasActiveScreenSourceSelection: coordinator.hasActiveScreenSourceSelection
            )
        ) {
            self.coordinator.setCameraInset(alignment: alignment, shape: shape, size: size)
        }
    }

    func applySceneMutation(
        _ activation: RecordingSceneMutation.PresetActivation,
        _ mutate: @escaping () -> Void
    ) {
        switch activation {
        case .pickScreenThenApply:
            mutate()
            syncSettingsAfterSceneChange()
            pickAndEnableScreenSource()
        case .apply:
            mutate()
            syncSettingsAfterSceneChange()
        }
    }

    var isSelectedLayerEnabled: Bool {
        settings.enabledSources.contains(selectedLayer.source)
    }

    var canEditScene: Bool {
        RecorderStudioEditPolicy.canEdit(state: state)
    }

    var canAdjustScreenCapture: Bool {
        RecorderStudioEditPolicy.canEdit(state: state)
    }

    var canManipulateCanvasItems: Bool {
        canEditScene
    }

    var canApplyCanvasEdit: Bool {
        canManipulateCanvasItems && previewStage.sceneID == coordinator.selectedSceneIDForCurrentLayout()
    }

    var canEditCameraCrop: Bool {
        canEditScene
    }

    var currentScreenSourceAspectRatio: CGFloat {
        coordinator.currentScreenSourceAspectRatio()
    }

    var currentCameraSourceAspectRatio: CGFloat {
        coordinator.currentCameraSourceAspectRatio()
    }

    func syncPreviewInteractionState() {
        previewStage.allowsLayerInteraction = canManipulateCanvasItems && !canvas.isScreenCropModeEnabled && !canvas.isCameraCropModeEnabled
        previewStage.allowsCameraCropInteraction = canEditCameraCrop
        if !canEditCameraCrop {
            previewStage.cancelCameraCropEditing()
            canvas.isCameraCropModeEnabled = false
            cancelScreenCropMode()
        }
    }

    func selectLayer(_ layer: SceneLayerKind) {
        guard settings.enabledSources.contains(layer.source) else { return }
        inspectorSelection = layer == .secondCamera && settings.sceneLayout.secondCameraFrame != nil
            ? .secondCamera
            : .source(layer.source)
        previewStage.isBackgroundLayerSelected = false
        previewStage.selectedLayer = layer
    }

    func selectBackgroundLayer() {
        inspectorSelection = .canvas
        previewStage.isBackgroundLayerSelected = true
    }

    func selectLayoutInspector() {
        inspectorSelection = .layout
        previewStage.isBackgroundLayerSelected = false
    }

    func selectSource(_ source: CaptureSource) {
        guard isSourceConfigured(source) else { return }
        inspectorSelection = .source(source)
        previewStage.isBackgroundLayerSelected = false
        switch source {
        case .screen:
            selectLayer(.screen)
        case .camera:
            selectLayer(.camera)
        case .microphone, .systemAudio:
            break
        }
    }

    func fitSelectedLayer() {
        coordinator.fitSceneLayer(selectedLayer)
        syncSettings()
    }

    func fitSelectedLayer(scale: CGFloat) {
        coordinator.fitSceneLayer(selectedLayer, scale: scale)
        syncSettings()
    }

    func finishSceneLayerResize(_ layer: SceneLayerKind) {
        guard layer == .screen, supportsScreenWindowScaling else { return }
        screenCaptureAreaSelection = .activeWindow
        scheduleTargetWindowFit()
    }

    func setScreenSource(_ binding: ScreenSourceBinding) {
        cancelScheduledTargetWindowFit()
        coordinator.resetWindowFitLoopGuard()
        if binding.kind == .application {
            lastApplicationScreenSourceBinding = binding
        }
        let autoFitWindowZoom = binding.kind == .display ? nil : screenSource.targetWindowZoom
        coordinator.setScreenSource(binding, autoFitWindowZoom: autoFitWindowZoom)
        syncSettings()
        screenCaptureAreaSelection = binding.kind == .display ? .fullDisplay : .activeWindow
        detailMessage = state == .idle ? "Screen source set to \(binding.displayName)." : "Switching screen source…"
    }

    var canUseAppOnlyCapture: Bool {
        ScreenSourceCatalog.canUseAppOnlyCapture(
            current: settings.screenSourceBinding,
            lastApplication: lastApplicationScreenSourceBinding,
            available: availableScreenSources
        )
    }

    func setAppOnlyCapture(_ enabled: Bool) {
        if enabled {
            guard settings.screenSourceBinding?.kind != .application else { return }
            let binding = lastApplicationScreenSourceBinding
                ?? availableScreenSources.first(where: { $0.binding.kind == .application })?.binding
            guard let binding else { return }
            setScreenSource(binding)
        } else if settings.screenSourceBinding?.kind == .application {
            setFullDisplayScreenCapture()
        }
    }

    func setWindowOnlyCapture() {
        cancelScheduledTargetWindowFit()
        if settings.screenSourceBinding?.kind == .window {
            screenCaptureAreaSelection = .activeWindow
            fitCurrentScreenWindow(zoom: screenSource.targetWindowZoom)
            syncSettings()
            refreshTargetWindow()
            return
        }
        if let binding = preferredWindowBindingForCurrentSource() {
            setScreenSource(binding)
            return
        }
        if settings.screenSourceBinding?.kind == .application {
            detailMessage = "No window source available for \(settings.screenSourceBinding?.displayName ?? "this app")."
            return
        }
        fitScreenItemToFrontWindow()
    }

    func setFullDisplayScreenCapture() {
        cancelScheduledTargetWindowFit()
        cancelScreenCropMode()
        let displayID = settings.screenSourceBinding?.displayID ?? settings.selectedDisplayID
        coordinator.setScreenSource(.display(id: displayID))
        coordinator.clearScreenCrop()
        syncSettings()
        screenCaptureAreaSelection = .fullDisplay
        detailMessage = "Screen source set to full display."
    }

    func preferredWindowBindingForCurrentSource() -> ScreenSourceBinding? {
        guard let currentSource = settings.screenSourceBinding else { return nil }
        return ScreenSourceCatalog.preferredWindowBinding(
            context: WindowSourceSelectionContext(
                currentSource: currentSource,
                targetWindow: screenSource.targetWindowInfo,
                availableSources: availableScreenSources
            )
        )
    }

    func syncSelectedSource() {
        switch inspectorSelection {
        case .source(let source) where isSourceConfigured(source):
            return
        case .secondCamera where isSourceConfigured(.camera) && settings.sceneLayout.secondCameraFrame != nil:
            return
        case .canvas, .layout:
            return
        case .color where isSourceConfigured(.camera):
            return
        case .source, .secondCamera, .color:
            break
        }
        inspectorSelection = RecorderInspectorSelection.initial(settings: settings)
        if let selectedLayer = inspectorSelection.sceneLayer {
            previewStage.selectedLayer = selectedLayer
        }
    }

}

struct RecentSceneReset: Equatable {
    let id = UUID()
    let sceneID: UUID
    let sceneName: String
    let undo: SceneResetUndo
}
