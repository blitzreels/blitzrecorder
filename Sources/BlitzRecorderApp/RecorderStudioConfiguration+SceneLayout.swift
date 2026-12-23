import CoreGraphics
import Foundation

@MainActor
extension RecorderStudioConfiguration {
    func setCameraCrop(_ change: CameraCropChange) {
        guard sceneChangeIsAllowed() else { return }
        let amount = SourceCropGeometry.clampedAmount(change.crop.amount)
        let position = SourceCropGeometry.clampedPosition(change.crop.position)
        if change.layer == .secondCamera {
            settings.secondCameraCropAmount = amount
            settings.secondCameraCropPosition = position
        } else {
            settings.cameraCropAmount = amount
            settings.cameraCropPosition = position
        }
        settings.cameraContentMode = .fill
        persist()
        updateRecordingScene?(.cut)
    }

    func setSceneLayer(
        _ kind: SceneLayerKind,
        frame: CGRect,
        transition: RecordingSceneTransition = .cut
    ) {
        guard sceneChangeIsAllowed() else { return }
        settings.selectedScenePreset = nil
        var screenCaptureConfigurationChanged = false
        switch kind {
        case .screen:
            let nextFrame = SceneLayerResizing.clamped(frame)
            if settings.sceneLayout.screenFrame != nextFrame, settings.screenCrop != nil {
                settings.screenCrop = nil
                screenCaptureConfigurationChanged = true
            }
            settings.sceneLayout.screenFrame = nextFrame
        case .camera, .secondCamera:
            settings.sceneLayout.setFrame(SceneLayerResizing.clamped(frame), for: kind)
        }
        persist()
        updateRecordingScene?(transition)
        if screenCaptureConfigurationChanged {
            onScreenCaptureConfigurationChanged?()
        }
    }

    func setCameraCropAmount(_ amount: CGPoint) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraCropAmount = SourceCropGeometry.clampedAmount(amount)
        persist()
        updateRecordingScene?(.cut)
    }

    func setCameraCropPosition(_ position: CGPoint) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraCropPosition = SourceCropGeometry.clampedPosition(position)
        persist()
        updateRecordingScene?(.cut)
    }

    func setCanvasBackgroundStyle(_ style: CanvasBackgroundStyle) {
        guard sceneChangeIsAllowed() else { return }
        settings.canvasBackgroundStyle = style
        if !style.supportsBackgroundAnimation {
            settings.canvasBackgroundAnimated = false
        }
        persist()
        updateRecordingScene?(.cut)
    }

    func setCanvasBackgroundAnimated(_ animated: Bool) {
        guard sceneChangeIsAllowed() else { return }
        settings.canvasBackgroundAnimated = animated && settings.canvasBackgroundStyle.supportsBackgroundAnimation
        persist()
        updateRecordingScene?(.cut)
    }

    func setPauseMessage(_ message: String) {
        guard sceneChangeIsAllowed() else { return }
        settings.sceneArtwork?.includesPauseTitle = false
        settings.pauseMessage = message
        persist()
        updateRecordingScene?(.cut)
    }

    func applyCanvasLook(_ look: CanvasLook) {
        guard sceneChangeIsAllowed() else { return }
        let changesPadding = settings.canvasPadding != look.padding
        settings.canvasBackgroundStyle = look.background
        settings.canvasBackgroundAnimated = false
        settings.canvasPadding = look.padding
        settings.screenCornerRadius = look.radius
        settings.screenShadowEnabled = look.shadow
        persist()
        updateRecordingScene?(.cut)
        if changesPadding { autoFitSelectedScreenWindow?() }
    }

    func setCanvasPadding(_ padding: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        settings.canvasPadding = CaptureValueClamps.canvasPadding(padding)
        persist()
        updateRecordingScene?(.cut)
        autoFitSelectedScreenWindow?()
    }

    func setCameraContentMode(_ mode: CameraContentMode) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraContentMode = mode
        persist()
        updateRecordingScene?(.cut)
    }

    func setScreenContentMode(_ mode: CameraContentMode) {
        guard sceneChangeIsAllowed() else { return }
        settings.screenContentMode = mode
        persist()
        updateRecordingScene?(.cut)
    }

    func setCameraFramePadding(_ padding: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraFramePadding = 0
        persist()
        updateRecordingScene?(.cut)
    }

    func setScreenCornerRadius(_ radius: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        settings.screenCornerRadius = CaptureValueClamps.screenCornerRadius(radius)
        persist()
        updateRecordingScene?(.cut)
    }

    func setCameraCornerRadius(_ radius: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraCornerRadius = CaptureValueClamps.cameraCornerRadius(radius)
        persist()
        updateRecordingScene?(.cut)
    }

    func setScreenShadowEnabled(_ enabled: Bool) {
        guard sceneChangeIsAllowed() else { return }
        settings.screenShadowEnabled = enabled
        persist()
        updateRecordingScene?(.cut)
    }

    func setCameraShadowEnabled(_ enabled: Bool) {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraShadowEnabled = enabled
        persist()
        updateRecordingScene?(.cut)
    }

    func setSceneLayout(_ sceneLayout: SceneLayout) {
        guard sceneChangeIsAllowed() else { return }
        let nextScreenFrame = SceneLayerResizing.clamped(sceneLayout.screenFrame)
        let nextCameraFrame = SceneLayerResizing.clamped(sceneLayout.cameraFrame)
        let screenCaptureConfigurationChanged = settings.sceneLayout.screenFrame != nextScreenFrame
            && settings.screenCrop != nil
        settings.selectedScenePreset = nil
        if screenCaptureConfigurationChanged {
            settings.screenCrop = nil
        }
        settings.sceneLayout.screenFrame = nextScreenFrame
        settings.sceneLayout.cameraFrame = nextCameraFrame
        settings.sceneLayout.layerOrder = sceneLayout.layerOrder
        persist()
        updateRecordingScene?(.cut)
        if screenCaptureConfigurationChanged {
            onScreenCaptureConfigurationChanged?()
        }
    }

    /// The selected scene as it is now, so a reset can be undone.
    func sceneResetUndo() -> SceneResetUndo {
        SceneResetUndo(
            sceneLayout: settings.sceneLayout,
            cameraContentMode: settings.cameraContentMode,
            selectedScenePreset: settings.selectedScenePreset
        )
    }

    func restoreScene(_ undo: SceneResetUndo) {
        guard sceneChangeIsAllowed() else { return }
        settings.sceneLayout = undo.sceneLayout
        settings.cameraContentMode = undo.cameraContentMode
        settings.selectedScenePreset = undo.selectedScenePreset
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
    }

    func resetSceneLayout() {
        guard sceneChangeIsAllowed() else { return }
        settings.cameraContentMode = .fill
        if let preset = sceneLibrary.selectedScene(layout: settings.layout)?.snapshot.selectedScenePreset,
           preset.supports(settings.layout) {
            settings = RecordingSceneMutation.applyingPreset(
                preset,
                to: settings,
                screenAspectRatio: screenAspectRatio(),
                cameraAspectRatio: cameraAspectRatio()
            )
        } else {
            settings.selectedScenePreset = nil
            settings.sceneLayout = SceneLayout.defaultLayout(
                for: settings.layout,
                screenAspectRatio: screenAspectRatio(),
                cameraAspectRatio: cameraAspectRatio()
            )
        }
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
        autoFitSelectedScreenWindow?()
    }

    func applyScenePreset(_ preset: ScenePreset) {
        guard sceneChangeIsAllowed() else { return }
        guard preset.supports(settings.layout) else { return }
        let cameraWasVisible = settings.visibleSources.contains(.camera)
        settings = RecordingSceneMutation.applyingPreset(
            preset,
            to: settings,
            screenAspectRatio: screenAspectRatio(),
            cameraAspectRatio: cameraAspectRatio()
        )
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
        let cameraIsVisible = settings.visibleSources.contains(.camera)
        if cameraWasVisible != cameraIsVisible {
            onCameraConfigurationChanged?()
        }
        autoFitSelectedScreenWindow?()
    }

    func setScreenSplitHeight(_ height: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        guard settings.layout == .vertical else { return }
        let cameraWasVisible = settings.visibleSources.contains(.camera)
        settings = RecordingSceneMutation.applyingScreenSplit(
            height: height,
            to: settings,
            screenAspectRatio: screenAspectRatio()
        )
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
        if !cameraWasVisible {
            onCameraConfigurationChanged?()
        }
        autoFitSelectedScreenWindow?()
    }

    func setScreenSplit(_ request: SceneLayout.ScreenSplitRequest) {
        guard sceneChangeIsAllowed() else { return }
        guard settings.layout == .vertical else { return }
        let cameraWasVisible = settings.visibleSources.contains(.camera)
        settings = RecordingSceneMutation.applyingScreenSplit(request, to: settings)
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
        if !cameraWasVisible {
            onCameraConfigurationChanged?()
        }
        autoFitSelectedScreenWindow?()
    }

    func setSideBySideLayout(_ request: SceneLayout.SideBySideRequest) {
        guard sceneChangeIsAllowed() else { return }
        guard settings.sceneLayout.cameraSide != nil else { return }
        settings.sceneLayout = SceneLayout.sideBySideLayout(request)
        persist()
        updateRecordingScene?(.cut)
        onScreenCaptureConfigurationChanged?()
        autoFitSelectedScreenWindow?()
    }

    func setCameraInset(
        alignment: CameraInsetAlignment,
        shape: CameraInsetShape,
        size: CGFloat
    ) {
        guard sceneChangeIsAllowed() else { return }
        let screenWasVisible = settings.visibleSources.contains(.screen)
        let cameraWasVisible = settings.visibleSources.contains(.camera)
        let mutation = RecordingSceneMutation.applyingCameraInset(
            alignment: alignment,
            shape: shape,
            size: size,
            to: settings,
            screenAspectRatio: screenAspectRatio(),
            cameraAspectRatio: cameraAspectRatio()
        )
        settings = mutation.settings
        persist()
        updateRecordingScene?(.cut)
        if mutation.clearedScreenCrop || !screenWasVisible {
            onScreenCaptureConfigurationChanged?()
        }
        if !cameraWasVisible {
            onCameraConfigurationChanged?()
        }
        autoFitSelectedScreenWindow?()
    }

    @discardableResult
    func fitScreenToAvailableSlot() -> CGRect {
        guard sceneChangeIsAllowed() else { return settings.sceneLayout.screenFrame }
        let screenSlot = SceneSlotGeometry.screenSlot(
            in: settings.sceneLayout,
            enabledSources: settings.enabledSources
        )
        settings.selectedScenePreset = nil
        settings.sceneLayout.screenFrame = SceneLayerResizing.clamped(screenSlot)
        settings.screenCrop = nil
        persist()
        updateRecordingScene?(.sceneSwitch)
        onScreenCaptureConfigurationChanged?()
        return settings.sceneLayout.screenFrame
    }

    func setSceneLayerOrder(_ order: [SceneLayerKind]) {
        guard sceneChangeIsAllowed() else { return }
        guard Set(order) == Set(SceneLayerKind.persistedOrderKinds),
              order.count == SceneLayerKind.persistedOrderKinds.count else {
            return
        }
        settings.selectedScenePreset = nil
        settings.sceneLayout.layerOrder = order
        persist()
        updateRecordingScene?(.sceneSwitch)
    }

    func fitSceneLayer(_ kind: SceneLayerKind, scale: CGFloat = 1) {
        let sourceAspectRatio: CGFloat
        switch kind {
        case .screen:
            sourceAspectRatio = screenAspectRatio()
        case .camera, .secondCamera:
            sourceAspectRatio = cameraAspectRatio()
        }
        setSceneLayer(
            kind,
            frame: SceneLayerFit.frame(.init(
                kind: kind,
                layout: settings.sceneLayout,
                visibleSources: settings.visibleSources,
                removesCameraBackgroundAfterRecording: settings.removesCameraBackgroundAfterRecording,
                sourceAspectRatio: sourceAspectRatio,
                canvasAspectRatio: settings.layout.aspectRatio,
                scale: scale
            )),
            transition: .sceneSwitch
        )
    }

    func beginScreenCropEditing() {
        guard sceneChangeIsAllowed() else { return }
        if let next = RecordingSceneMutation.clearingIncompatibleScreenCrop(settings) {
            settings = next
            persist()
        }
        isEditingScreenCrop = true
        onScreenCaptureConfigurationChanged?()
    }

    func endScreenCropEditing() {
        guard isEditingScreenCrop else { return }
        isEditingScreenCrop = false
        onScreenCaptureConfigurationChanged?()
    }

    func setScreenCrop(_ crop: CGRect?) {
        guard sceneChangeIsAllowed() else { return }
        if let crop {
            settings.screenCrop = CaptureValueClamps.persistedScreenCrop(crop)
        } else {
            settings.screenCrop = nil
        }
        persist()
        updateRecordingScene?(.cut)
        onScreenCaptureConfigurationChanged?()
    }

    func setScreenWindowZoom(_ zoom: CGFloat) {
        guard sceneChangeIsAllowed() else { return }
        let zoom = ScreenSourceZoomGeometry.clamped(zoom)
        guard abs(settings.screenWindowZoom - zoom) > 0.0001 else { return }
        settings.screenWindowZoom = zoom
        persist()
    }

    func clearScreenCrop() {
        settings.screenCrop = nil
        persist()
        updateRecordingScene?(.cut)
        onScreenCaptureConfigurationChanged?()
    }

    func clearCustomScreenCrop() {
        guard settings.screenCrop != nil else { return }
        clearScreenCrop()
    }

    func screenSettingsWithoutCrop() -> RecordingSettings {
        var settings = settings
        settings.screenCrop = nil
        return settings
    }

    func noteScreenSourceAspectRatio(_ aspectRatio: CGFloat) {
        guard aspectRatio > 0 else { return }
        if let current = currentPickedScreenSourceAspectRatio, abs(current - aspectRatio) > 0.0005 {
            layoutLog.notice("source aspect \(current, format: .fixed(precision: 4)) -> \(aspectRatio, format: .fixed(precision: 4))")
        }
        currentPickedScreenSourceAspectRatio = aspectRatio
    }

    @discardableResult
    func refitCameraInsetFrame(sourceAspectRatio: CGFloat) -> Bool {
        let frame = settings.sceneLayout.cameraFrame
        guard SceneLayout.isCameraInsetFrame(frame) else { return false }
        let next = SceneLayout.cameraInsetFrame(
            for: settings.layout,
            alignment: SceneLayout.cameraInsetAlignment(for: frame),
            shape: settings.sceneLayout.cameraInsetShape(in: settings.layout),
            size: settings.sceneLayout.cameraInsetSize(in: settings.layout),
            sourceAspectRatio: sourceAspectRatio
        )
        let epsilon: CGFloat = 0.0005
        guard abs(next.minX - frame.minX) > epsilon
            || abs(next.minY - frame.minY) > epsilon
            || abs(next.width - frame.width) > epsilon
            || abs(next.height - frame.height) > epsilon else { return false }
        settings.sceneLayout.cameraFrame = next
        return true
    }

    /// The tiles a two-camera scene in these settings was laid out with, or nil once a camera was moved by hand.
    func sceneTiles(in settings: RecordingSettings) -> SceneTiles? {
        settings.sceneLayout.matchingTiles(.init(
            includesScreen: settings.selectedScenePreset == .twoCamerasScreen,
            layout: settings.layout,
            screenAspectRatio: screenAspectRatio(),
            cameraAspectRatio: cameraAspectRatio()
        ))
    }

    /// Lays both cameras (and the screen) of the current two-camera scene out as these tiles.
    func applySceneTiles(_ tiles: SceneTiles) {
        guard sceneChangeIsAllowed(), settings.sceneLayout.secondCameraFrame != nil else { return }
        let layout = SceneLayout.tiledLayout(.init(
            tiles: tiles,
            includesScreen: settings.selectedScenePreset == .twoCamerasScreen,
            layout: settings.layout,
            screenAspectRatio: screenAspectRatio(),
            cameraAspectRatio: cameraAspectRatio()
        ))
        settings.sceneLayout.screenFrame = layout.screenFrame
        settings.sceneLayout.cameraFrame = layout.cameraFrame
        settings.sceneLayout.secondCameraFrame = layout.secondCameraFrame
        settings.cameraContentMode = .fill
        persist()
        updateRecordingScene?(.cut)
        onScreenCaptureConfigurationChanged?()
    }

    private func sceneChangeIsAllowed() -> Bool {
        guard allowsSceneChanges else {
            onMessage?("Scene layout is locked while saving.")
            return false
        }
        return true
    }
}

struct SceneResetUndo: Equatable {
    let sceneLayout: SceneLayout
    let cameraContentMode: CameraContentMode
    let selectedScenePreset: ScenePreset?
}
