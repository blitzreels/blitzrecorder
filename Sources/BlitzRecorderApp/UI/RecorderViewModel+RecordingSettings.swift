import CoreGraphics
import Foundation

extension RecorderViewModel {
    func setCanvasBackgroundStyle(_ style: CanvasBackgroundStyle) {
        coordinator.setCanvasBackgroundStyle(style)
        previewStage.canvasBackgroundStyle = coordinator.settings.canvasBackgroundStyle
        previewStage.canvasBackgroundAnimated = coordinator.settings.canvasBackgroundAnimated
        syncSettings()
    }

    func setCanvasBackgroundAnimated(_ animated: Bool) {
        coordinator.setCanvasBackgroundAnimated(animated)
        previewStage.canvasBackgroundAnimated = coordinator.settings.canvasBackgroundAnimated
        syncSettings()
    }

    func setPauseMessage(_ message: String) {
        coordinator.setPauseMessage(message)
        syncSettings()
    }

    func applyCanvasLook(_ look: CanvasLook) {
        coordinator.applyCanvasLook(look)
        syncSettings()
    }

    func setCanvasPadding(_ padding: CGFloat) {
        coordinator.setCanvasPadding(padding)
        syncSettings()
    }

    func setResolution(_ resolution: OutputResolution) {
        coordinator.setOutputResolution(resolution)
        syncSettings()
    }

    func setFormat(_ format: OutputVideoFormat) {
        coordinator.setOutputVideoFormat(format)
        syncSettings()
    }

    func setFrameRate(_ fps: Int) {
        coordinator.setFramesPerSecond(fps)
        syncSettings()
    }

    func setCustomVideoBitrate(_ bitrate: Int?) {
        coordinator.setCustomVideoBitrate(bitrate)
        syncSettings()
    }

    func setAudioQuality(_ quality: AudioQuality) {
        coordinator.setAudioQuality(quality)
        syncSettings()
    }

    func setSourceAudioFormat(_ format: SourceAudioFormat) {
        coordinator.setSourceAudioFormat(format)
        syncSettings()
    }

    func setMicrophoneGain(_ gain: Double) {
        coordinator.setMicrophoneGain(gain)
        syncSettings()
    }

    func setSystemAudioGain(_ gain: Double) {
        coordinator.setSystemAudioGain(gain)
        syncSettings()
    }

    func setCameraBackgroundRemovalAfterRecording(_ enabled: Bool) {
        coordinator.setCameraBackgroundRemovalAfterRecording(enabled)
        syncSettings()
        onCameraBackgroundRemovalChanged?()
    }

    func setSourceFilesSaved(_ enabled: Bool) {
        coordinator.setSourceFilesSaved(enabled)
        syncSettings()
    }

    func setRecorderUIIncluded(_ included: Bool) {
        coordinator.setRecorderUIIncluded(included)
        syncSettings()
        Task { [weak self] in await self?.refreshSources() }
    }

    func setChromePrivacy(_ options: ChromePrivacy.Options) {
        coordinator.setChromePrivacy(options)
        syncSettings()
    }

    func setCursorIncluded(_ included: Bool) {
        coordinator.setCursorIncluded(included)
        syncSettings()
    }

    func setCameraGrade(_ grade: CameraColorGrade) {
        coordinator.setCameraGrade(grade)
        syncSettings()
    }

    func previewCameraGrade(_ grade: CameraColorGrade) {
        previewStage.cameraPreview.grade = grade
    }

    func requestCameraStill(_ handler: @escaping @MainActor (CGImage?) -> Void) {
        previewStage.cameraPreview.requestStillFrame(handler)
    }

    func setRuleOfThirds(_ enabled: Bool) {
        coordinator.setRuleOfThirdsOverlayVisible(enabled)
        syncSettings()
    }

    func setSocialSafeZoneOverlay(_ overlay: SocialVideoSafeZone) {
        coordinator.setSocialSafeZoneOverlay(overlay)
        syncSettings()
    }

    func setDisplay(_ id: String?) {
        coordinator.setDisplay(id: id)
        syncSettings()
    }
}
