import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Metal

struct MetalExportSourceDescriptor: @unchecked Sendable {
    let kind: SceneLayerKind
    let feed: String
    let trackID: CMPersistentTrackID
    let preferredTransform: CGAffineTransform
    let leadingFrame: ExportLeadingFrame
}

struct MetalExportInstructionRequest {
    let timeRange: CMTimeRange
    let scene: RecordingScene
    let settings: RecordingSettings
    let activeLayerOrder: [SceneLayerKind]
    let sourceDescriptors: [MetalExportSourceDescriptor]
    var edits: TimelineEdits = .empty
    var timeMap: TimelineTimeMap = .identity(takeDuration: MediaTime.zero)
    var cursorTrack: CursorPresentationTrack = .empty
    var preview: ExportPreviewSampler? = nil
}

final class MetalExportInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening: Bool
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let scene: RecordingScene
    let settings: RecordingSettings
    let sourceDescriptors: [MetalExportSourceDescriptor]

    let edits: TimelineEdits
    let captionTimeline: CaptionTimeline
    let timeMap: TimelineTimeMap
    let cursorTrack: CursorPresentationTrack
    let preview: ExportPreviewSampler?

    init(_ request: MetalExportInstructionRequest) {
        edits = request.edits
        captionTimeline = CaptionTimeline(.init(track: request.edits.captions, cuts: request.edits.cuts))
        timeMap = request.timeMap
        cursorTrack = request.cursorTrack
        preview = request.preview
        timeRange = request.timeRange
        scene = request.scene
        settings = request.settings
        containsTweening = request.scene.canvasBackgroundAnimated || request.edits.zoom.isActive || request.edits.cameraFollowsZoom
            || !captionTimeline.cues.isEmpty
            || request.edits.chromePrivacy?.options.enabled == true
            || !request.edits.privacyMasks.isEmpty || !request.edits.textOverlays.isEmpty || !request.cursorTrack.isEmpty
        let availableFeeds = Set(request.sourceDescriptors.map(\.feed))
        sourceDescriptors = request.activeLayerOrder.compactMap { kind in
            let feed = request.scene.feed(for: kind, available: availableFeeds)
            return request.sourceDescriptors.first { $0.kind == kind && $0.feed == feed }
        }
        requiredSourceTrackIDs = sourceDescriptors.map {
            NSNumber(value: $0.trackID)
        }
        super.init()
    }

    func sourceDescriptor(for kind: SceneLayerKind) -> MetalExportSourceDescriptor? {
        sourceDescriptors.first { $0.kind == kind }
    }
}

final class MetalExportVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let supportsWideColorSourceFrames = true
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA
        ],
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()
    ]

    private let renderQueue = DispatchQueue(
        label: "blitzrecorder.export.metal-compositor",
        qos: .utility,
        attributes: .concurrent
    )
    private let renderGroup = DispatchGroup()
    private let stateLock = NSLock()
    private let rendererPool = MetalExportRendererPool()
    private var generation = 0

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        rendererPool.reset()
    }

    func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        stateLock.lock()
        let requestGeneration = generation
        stateLock.unlock()
        renderGroup.enter()
        renderQueue.async { [self] in
            defer { renderGroup.leave() }
            guard isCurrentGeneration(requestGeneration) else {
                asyncVideoCompositionRequest.finishCancelledRequest()
                return
            }
            render(asyncVideoCompositionRequest)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        stateLock.lock()
        generation += 1
        stateLock.unlock()
        renderGroup.wait()
    }

    private func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? MetalExportInstruction else {
            request.finish(with: MetalExportCompositorError.invalidInstruction)
            return
        }
        guard let outputBuffer = request.renderContext.newPixelBuffer() else {
            request.finish(with: MetalExportCompositorError.outputBufferUnavailable)
            return
        }

        var screenFrame = sourceFrame(SourceFrameRequest(
            kind: .screen,
            instruction: instruction,
            compositionRequest: request
        ))
        var cameraFrame = sourceFrame(SourceFrameRequest(
            kind: .camera,
            instruction: instruction,
            compositionRequest: request
        ))
        var secondCameraFrame = sourceFrame(SourceFrameRequest(
            kind: .secondCamera,
            instruction: instruction,
            compositionRequest: request
        ))
        let sceneShowsVideo = !instruction.scene.enabledSources.isDisjoint(with: [.screen, .camera])
        guard screenFrame != nil || cameraFrame != nil || secondCameraFrame != nil || !sceneShowsVideo else {
            request.finish(with: MetalExportCompositorError.sourceFramesUnavailable(request.compositionTime.seconds))
            return
        }

        let renderer = rendererPool.acquire()
        defer { rendererPool.release(renderer) }
        let phase = instruction.scene.hasAnimatedBackground
            ? (request.compositionTime.seconds / CanvasAppearance.animationLoopDuration)
                .truncatingRemainder(dividingBy: 1)
            : nil
        let takeTime = instruction.timeMap.takeSeconds(forOutputSeconds: request.compositionTime.seconds)
        if let frame = screenFrame {
            screenFrame = LiveCompositorImageFrame(image: PrivacyMaskRenderer.render(.init(
                image: frame.image, masks: instruction.edits.screenMasks(at: takeTime), source: .screen, time: takeTime,
                bake: renderer.bakedPrivacyPatch)))
        }
        // The cursor goes over the privacy masks: under a blur, its movement made the blur slow to prepare.
        if let frame = screenFrame,
           let sample = instruction.cursorTrack.sample(.init(time: takeTime, style: instruction.edits.cursorStyle, timeMap: instruction.timeMap)) {
            screenFrame = LiveCompositorImageFrame(image: CursorPresentationRenderer.composite(.init(
                image: frame.image, sample: sample, style: instruction.edits.cursorStyle)))
        }
        if let frame = cameraFrame {
            cameraFrame = LiveCompositorImageFrame(image: PrivacyMaskRenderer.render(.init(
                image: frame.image, masks: instruction.edits.privacyMasks, source: .camera, time: takeTime,
                bake: renderer.bakedPrivacyPatch)))
        }
        if let frame = secondCameraFrame {
            secondCameraFrame = LiveCompositorImageFrame(image: PrivacyMaskRenderer.render(.init(
                image: frame.image, masks: instruction.edits.privacyMasks, source: .secondCamera, time: takeTime,
                bake: renderer.bakedPrivacyPatch)))
        }
        let size = request.renderContext.size
        let context = instruction.edits.cameraFollowsZoom ? CameraMotionContext(
            interactions: instruction.cursorTrack.interactions, timeMap: instruction.timeMap, canvas: size,
            screenAspect: screenFrame.map { $0.image.extent.width / max(1, $0.image.extent.height) }
        ) : nil
        let scene = TimelineOverlayRenderer.scene(.init(
            scene: instruction.scene, edits: instruction.edits, time: takeTime, cameraContext: context
        ))
        var overlays = instruction.edits.textOverlays.compactMap { overlay -> CIImage? in
            guard overlay.opacity(at: takeTime) > 0,
                  let sprite = TimelineOverlayRenderer.sprite(.init(overlay: overlay, size: size)) else { return nil }
            return sprite.compositedImage(canvasSize: size).applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: overlay.opacity(at: takeTime))
            ])
        }
        if let cue = instruction.captionTimeline.cue(at: takeTime),
           let sprite = CaptionRenderer.sprite(.init(.init(cue: cue, track: instruction.edits.captions, canvasSize: size))) {
            overlays.append(sprite.compositedImage(canvasSize: size))
        }
        let rendered = renderer.render(LiveCompositorImageRenderRequest(
            screenFrame: screenFrame,
            cameraFrame: cameraFrame,
            secondCameraFrame: secondCameraFrame,
            scene: scene,
            settings: instruction.settings,
            backgroundPhase: phase,
            outputBuffer: outputBuffer,
            overlays: overlays
        ))
        if rendered {
            instruction.preview?.sample(.init(buffer: outputBuffer, time: request.compositionTime.seconds))
            request.finish(withComposedVideoFrame: outputBuffer)
        } else {
            request.finish(with: MetalExportCompositorError.renderFailed)
        }
    }

    private func sourceFrame(_ request: SourceFrameRequest) -> LiveCompositorImageFrame? {
        guard let descriptor = request.instruction.sourceDescriptor(for: request.kind) else { return nil }
        let grade = request.kind == .screen ? nil : request.instruction.edits.cameraGrades[descriptor.feed]
        var image: CIImage
        if let pixelBuffer = request.compositionRequest.sourceFrame(byTrackID: descriptor.trackID) {
            image = grade?.sourceLook.isLog == true
                ? CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: NSNull()])
                : CIImage(cvPixelBuffer: pixelBuffer)
        } else if let first = descriptor.leadingFrame.image(at: request.compositionRequest.compositionTime) {
            image = CIImage(cgImage: first)
        } else {
            return nil
        }
        if !descriptor.preferredTransform.isIdentity {
            image = image.transformed(by: descriptor.preferredTransform)
        }
        let extent = image.extent
        if extent.minX != 0 || extent.minY != 0 {
            image = image.transformed(
                by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            )
        }
        if request.kind == .screen,
           let contentRect = request.instruction.scene.screenSourceGeometry.recordedContentRect {
            image = ScreenContentRegion.cropped(.init(image: image, normalizedRect: contentRect))
        }
        if let grade {
            image = grade.applied(to: image)
        }
        return LiveCompositorImageFrame(image: image)
    }

    private func isCurrentGeneration(_ value: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return value == generation
    }
}

private struct SourceFrameRequest {
    let kind: SceneLayerKind
    let instruction: MetalExportInstruction
    let compositionRequest: AVAsynchronousVideoCompositionRequest
}

private final class MetalExportRendererPool: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore: DispatchSemaphore
    private var renderers: [LiveCompositorRenderer]

    init() {
        let count = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 3))
        semaphore = DispatchSemaphore(value: count)
        let popoutMasks = CameraPopoutMaskCache(detail: .fine)
        renderers = (0..<count).map { _ in LiveCompositorRenderer(popoutMasks: popoutMasks) }
    }

    func acquire() -> LiveCompositorRenderer {
        semaphore.wait()
        lock.lock()
        defer { lock.unlock() }
        return renderers.removeLast()
    }

    func release(_ renderer: LiveCompositorRenderer) {
        lock.lock()
        renderers.append(renderer)
        lock.unlock()
        semaphore.signal()
    }

    func reset() {
        lock.lock()
        for renderer in renderers {
            renderer.reset()
        }
        lock.unlock()
    }
}

private enum MetalExportCompositorError: LocalizedError, CustomNSError {
    static var errorDomain: String { "BlitzRecorder.Export" }

    case invalidInstruction
    case outputBufferUnavailable
    case sourceFramesUnavailable(Double)
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .invalidInstruction:
            "The Metal export instruction is invalid."
        case .outputBufferUnavailable:
            "The Metal export buffer pool is unavailable."
        case .sourceFramesUnavailable(let time):
            "The export stopped because no video frame could be read at \(String(format: "%.3f", time)) seconds."
        case .renderFailed:
            "The Metal exporter couldn't compose a video frame."
        }
    }
}
