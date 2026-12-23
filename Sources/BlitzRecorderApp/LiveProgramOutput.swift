import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Resolves the scene settings for a target virtual camera orientation so landscape (16:9) and vertical (9:16)
/// virtual cameras stay in sync whenever the user switches scenes in Studio.
enum LiveProgramSceneResolver {
    struct Request {
        let targetLayout: CaptureLayout
        let activeSettings: RecordingSettings
        let sceneLibrary: SceneLibrary?
    }

    static func settings(_ request: Request) -> RecordingSettings {
        var active = request.activeSettings
        active.outputResolution = .p1080
        guard request.targetLayout != active.layout else { return active }

        let desiredPreset = equivalentPreset(for: active, targetLayout: request.targetLayout)
        if let match = matchingScene(
            in: request.sceneLibrary?.scenes(for: request.targetLayout) ?? [],
            active: active,
            desiredPreset: desiredPreset,
            targetLayout: request.targetLayout
        ) {
            var resolved = match.snapshot.applying(to: active)
            resolved.layout = request.targetLayout
            resolved.outputResolution = .p1080
            resolved.screenCrop = match.snapshot.screenCrop
            resolved.canvasPadding = match.snapshot.canvasPadding
            resolved.screenCornerRadius = match.snapshot.screenCornerRadius
            resolved.screenShadowEnabled = match.snapshot.screenShadowEnabled
            resolved.cameraContentMode = match.snapshot.cameraContentMode
            resolved.cameraShadowEnabled = match.snapshot.cameraShadowEnabled
            return resolved
        }

        var fallback = active
        fallback.layout = request.targetLayout
        fallback.outputResolution = .p1080
        fallback.selectedScenePreset = desiredPreset
        fallback.sceneLayout = SceneLayout.presetLayout(desiredPreset, for: request.targetLayout)
        fallback.screenCrop = nil
        return fallback
    }

    static func equivalentPreset(for active: RecordingSettings, targetLayout: CaptureLayout) -> ScenePreset {
        if let preset = active.selectedScenePreset {
            return equivalentPreset(preset, targetLayout: targetLayout)
        }
        let hasScreen = active.visibleSources.contains(.screen)
        let hasCamera = active.visibleSources.contains(.camera)
        switch (hasScreen, hasCamera) {
        case (true, true): return targetLayout == .vertical ? .screenTop50 : .webcamLeft
        case (true, false): return .screenFullscreen
        case (false, true): return .webcamFullscreen
        case (false, false): return .pause
        }
    }

    private static func equivalentPreset(_ preset: ScenePreset, targetLayout: CaptureLayout) -> ScenePreset {
        switch preset {
        case .screenTop50, .screenTop70, .stackedHalves, .equalSplit, .webcamLeft, .cameraRight:
            return targetLayout == .vertical ? .screenTop50 : .webcamLeft
        case .screenFullscreen, .webcamFullscreen, .pause, .cameraInset, .screenInset,
             .screenFocus, .cameraFocus, .twoCameras, .twoCamerasScreen:
            return preset
        }
    }

    private static func matchingScene(
        in candidates: [RecordingSceneDefinition],
        active: RecordingSettings,
        desiredPreset: ScenePreset,
        targetLayout: CaptureLayout
    ) -> RecordingSceneDefinition? {
        guard !candidates.isEmpty else { return nil }
        func matchesPreset(_ scene: RecordingSceneDefinition) -> Bool {
            scene.snapshot.selectedScenePreset.map {
                equivalentPreset($0, targetLayout: targetLayout) == desiredPreset
            } ?? false
        }
        if let exact = candidates.first(where: {
            $0.snapshot.isLaunchScene == active.isLaunchScene
                && $0.snapshot.cameraFeeds == active.cameraFeeds
                && matchesPreset($0)
        }) {
            return exact
        }
        if let feedMatch = candidates.first(where: {
            !$0.snapshot.isLaunchScene
                && $0.snapshot.cameraFeeds == active.cameraFeeds
                && matchesPreset($0)
        }) {
            return feedMatch
        }
        return candidates.first(where: matchesPreset)
    }
}

/// Composes the studio scene the way a take would record it and publishes it as BlitzRecorder Camera, so LIVE
/// Studio, OBS, Videorc or Zoom show the scene without the editing UI around it. When the embedded camera extension
/// provides a vertical device, both 16:9 landscape and 9:16 vertical cameras publish simultaneously.
final class LiveProgramOutput: @unchecked Sendable {
    enum Source {
        case screen
        case camera
        case secondCamera
    }

    struct Picture {
        let source: Source
        let image: CIImage
    }

    private static let framesPerSecond = 30

    private let renderQueue = DispatchQueue(label: "blitzrecorder.live-program", qos: .userInteractive)
    private let renderer = LiveCompositorRenderer(popoutMasks: CameraPopoutMaskCache(detail: .live))
    private let primarySink: VirtualCameraSink
    private let verticalSink: VirtualCameraSink?
    private let lock = NSLock()
    private var screen: CIImage?
    private var camera: CIImage?
    private var secondCamera: CIImage?
    private var settings: RecordingSettings?
    private var sceneLibrary: SceneLibrary?
    private var timer: DispatchSourceTimer?
    private var pools: [CaptureLayout: (size: CGSize, pool: CVPixelBufferPool)] = [:]
    private var backgroundAnimationStart: TimeInterval?
    private var connected = false
    var onConnectionChange: (@MainActor (Bool) -> Void)?

    init(identity: VirtualCameraIdentity) {
        primarySink = VirtualCameraSink(deviceID: identity.deviceID)
        verticalSink = identity.verticalDeviceID.map(VirtualCameraSink.init(deviceID:))
    }

    var isRunning: Bool { lock.withLock { timer != nil } }

    func start(settings: RecordingSettings, sceneLibrary: SceneLibrary? = nil) {
        update(settings: settings, sceneLibrary: sceneLibrary)
        lock.withLock {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: renderQueue)
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(Self.framesPerSecond), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.renderFrame() }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        let timer = lock.withLock {
            let timer = self.timer
            self.timer = nil
            screen = nil
            camera = nil
            secondCamera = nil
            return timer
        }
        timer?.cancel()
        renderQueue.async { [self] in
            primarySink.disconnect()
            verticalSink?.disconnect()
            reportConnection(false)
            renderer.reset()
        }
    }

    func update(settings: RecordingSettings, sceneLibrary: SceneLibrary? = nil) {
        var live = settings
        live.outputResolution = .p1080
        lock.withLock {
            self.settings = live
            if let sceneLibrary {
                self.sceneLibrary = sceneLibrary
            }
        }
    }

    func note(_ picture: Picture) {
        lock.withLock {
            guard timer != nil else { return }
            switch picture.source {
            case .screen: screen = picture.image
            case .camera: camera = picture.image
            case .secondCamera: secondCamera = picture.image
            }
        }
    }

    private func renderFrame() {
        let snapshot = lock.withLock { (settings, sceneLibrary, screen, camera, secondCamera) }
        guard let activeSettings = snapshot.0 else { return }
        let library = snapshot.1
        let screenFrame = snapshot.2.map(LiveCompositorImageFrame.init)
        let grade = activeSettings.cameraGrade
        let cameraFrame = snapshot.3.map { LiveCompositorImageFrame(image: grade.applied(to: $0)) }
        let secondCameraFrame = snapshot.4.map { LiveCompositorImageFrame(image: grade.applied(to: $0)) }

        if let verticalSink {
            let landscapeSettings = LiveProgramSceneResolver.settings(.init(
                targetLayout: .horizontal,
                activeSettings: activeSettings,
                sceneLibrary: library
            ))
            let verticalSettings = LiveProgramSceneResolver.settings(.init(
                targetLayout: .vertical,
                activeSettings: activeSettings,
                sceneLibrary: library
            ))
            let landscapeScene = RecordingScene(settings: landscapeSettings)
            let verticalScene = RecordingScene(settings: verticalSettings)
            if !landscapeScene.hasAnimatedBackground && !verticalScene.hasAnimatedBackground {
                backgroundAnimationStart = nil
            }
            let landscapeConnected = renderAndSend(.init(
                settings: landscapeSettings,
                scene: landscapeScene,
                sink: primarySink,
                screenFrame: screenFrame,
                cameraFrame: cameraFrame,
                secondCameraFrame: secondCameraFrame
            ))
            let verticalConnected = renderAndSend(.init(
                settings: verticalSettings,
                scene: verticalScene,
                sink: verticalSink,
                screenFrame: screenFrame,
                cameraFrame: cameraFrame,
                secondCameraFrame: secondCameraFrame
            ))
            reportConnection(landscapeConnected || verticalConnected)
        } else {
            let scene = RecordingScene(settings: activeSettings)
            if !scene.hasAnimatedBackground {
                backgroundAnimationStart = nil
            }
            let sent = renderAndSend(.init(
                settings: activeSettings,
                scene: scene,
                sink: primarySink,
                screenFrame: screenFrame,
                cameraFrame: cameraFrame,
                secondCameraFrame: secondCameraFrame
            ))
            reportConnection(sent)
        }
    }

    private struct RenderTarget {
        let settings: RecordingSettings
        let scene: RecordingScene
        let sink: VirtualCameraSink
        let screenFrame: LiveCompositorImageFrame?
        let cameraFrame: LiveCompositorImageFrame?
        let secondCameraFrame: LiveCompositorImageFrame?
    }

    private func renderAndSend(_ target: RenderTarget) -> Bool {
        guard let output = outputBuffer(for: target.settings) else { return false }
        let rendered = renderer.render(LiveCompositorImageRenderRequest(
            screenFrame: target.screenFrame,
            cameraFrame: target.cameraFrame,
            secondCameraFrame: target.secondCameraFrame,
            scene: target.scene,
            settings: target.settings,
            backgroundPhase: backgroundPhase(for: target.scene),
            outputBuffer: output,
            overlays: target.settings.launchOverlay.visible
                ? LaunchCard.shared.overlays(.init(buffer: output, overlay: target.settings.launchOverlay)) : []
        ))
        guard rendered, let sampleBuffer = Self.sampleBuffer(output) else { return false }
        return target.sink.send(sampleBuffer)
    }

    private func outputBuffer(for settings: RecordingSettings) -> CVPixelBuffer? {
        let dimensions = ScreenCaptureGeometry.outputDimensions(for: settings)
        let size = CGSize(width: dimensions.width, height: dimensions.height)
        if pools[settings.layout]?.size != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: dimensions.width,
                kCVPixelBufferHeightKey as String: dimensions.height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &newPool)
            if let newPool {
                pools[settings.layout] = (size: size, pool: newPool)
            }
        }
        guard let pool = pools[settings.layout]?.pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    private func backgroundPhase(for scene: RecordingScene) -> Double? {
        guard scene.hasAnimatedBackground else {
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime
        let start = backgroundAnimationStart ?? now
        backgroundAnimationStart = start
        return ((now - start) / CanvasAppearance.animationLoopDuration).truncatingRemainder(dividingBy: 1)
    }

    private func reportConnection(_ isConnected: Bool) {
        guard isConnected != connected else { return }
        connected = isConnected
        let handler = onConnectionChange
        Task { @MainActor in handler?(isConnected) }
    }

    private static func sampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        )
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(framesPerSecond)),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sampleBuffer
        )
        return sampleBuffer
    }
}
