import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Composes the studio scene the way a take would record it and publishes it as BlitzRecorder Camera, so LIVE
/// Studio, OBS or Zoom show the scene without the editing UI around it. Runs whether or not a take is recording.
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
    private let sink: VirtualCameraSink
    private let lock = NSLock()
    private var screen: CIImage?
    private var camera: CIImage?
    private var secondCamera: CIImage?
    private var settings: RecordingSettings?
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var backgroundAnimationStart: TimeInterval?
    private var connected = false
    var onConnectionChange: (@MainActor (Bool) -> Void)?

    init(identity: VirtualCameraIdentity) {
        sink = VirtualCameraSink(identity: identity)
    }

    var isRunning: Bool { lock.withLock { timer != nil } }

    func start(settings: RecordingSettings) {
        update(settings: settings)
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
            sink.disconnect()
            reportConnection(false)
            renderer.reset()
        }
    }

    func update(settings: RecordingSettings) {
        var live = settings
        live.outputResolution = .p1080
        lock.withLock { self.settings = live }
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
        let snapshot = lock.withLock { (settings, screen, camera, secondCamera) }
        guard let settings = snapshot.0, let output = outputBuffer(for: settings) else { return }
        let grade = settings.cameraGrade
        let scene = RecordingScene(settings: settings)
        let rendered = renderer.render(LiveCompositorImageRenderRequest(
            screenFrame: snapshot.1.map(LiveCompositorImageFrame.init),
            cameraFrame: snapshot.2.map { LiveCompositorImageFrame(image: grade.applied(to: $0)) },
            secondCameraFrame: snapshot.3.map { LiveCompositorImageFrame(image: grade.applied(to: $0)) },
            scene: scene,
            settings: settings,
            backgroundPhase: backgroundPhase(for: scene),
            outputBuffer: output
        ))
        guard rendered, let sampleBuffer = Self.sampleBuffer(output) else { return }
        reportConnection(sink.send(sampleBuffer))
    }

    private func outputBuffer(for settings: RecordingSettings) -> CVPixelBuffer? {
        let dimensions = ScreenCaptureGeometry.outputDimensions(for: settings)
        let size = CGSize(width: dimensions.width, height: dimensions.height)
        if pool == nil || poolSize != size {
            poolSize = size
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: dimensions.width,
                kCVPixelBufferHeightKey as String: dimensions.height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &newPool)
            pool = newPool
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    private func backgroundPhase(for scene: RecordingScene) -> Double? {
        guard scene.canvasBackgroundAnimated, scene.canvasBackgroundStyle.supportsBackgroundAnimation else {
            backgroundAnimationStart = nil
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
