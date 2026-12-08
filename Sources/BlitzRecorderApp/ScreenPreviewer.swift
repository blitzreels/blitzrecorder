import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

struct ScreenPreviewFrame {
    let sampleBuffer: CMSampleBuffer
    let width: Int
    let height: Int
    let sourceAspectRatio: CGFloat
}

final class ScreenPreviewer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    typealias FrameHandler = @MainActor (ScreenPreviewFrame) -> Void
    typealias FailureHandler = @MainActor (Error) -> Void

    private let queue = DispatchQueue(label: "recorder.screen-preview")
    private let stateLock = NSLock()
    private var stream: SCStream?
    private var frameHandler: FrameHandler?
    private var sourceAspectRatio = SceneLayout.defaultScreenAspectRatio
    private var lastFrameTime = DispatchTime(uptimeNanoseconds: 0)
    private var lastContentRect: CGRect?
    private let pictureCropper = ScreenPictureCropper()
    var failureHandler: FailureHandler?

    var isRunning: Bool {
        stateLock.withLock { stream != nil }
    }

    func start(settings: RecordingSettings, filter pickedFilter: SCContentFilter?, frameHandler: @escaping FrameHandler) async throws -> ScreenSourceBinding? {
        try? await stop()
        self.frameHandler = frameHandler

        let configuration = SCStreamConfiguration()
        let filter: SCContentFilter
        let resolvedBinding: ScreenSourceBinding?

        if let pickedFilter {
            let pickedFilter = await ScreenCaptureGeometry.applyingRecorderVisibility(.init(
                filter: pickedFilter, includesRecorderUI: settings.includesRecorderUI))
            filter = pickedFilter
            resolvedBinding = await ScreenCaptureGeometry.persistentBinding(forPickedContent: pickedFilter)
            let screenSourceGeometry = ScreenCaptureGeometry.screenSourceGeometry(for: settings, pickedFilter: pickedFilter)
            sourceAspectRatio = screenSourceGeometry.aspectRatio()
            let dimensions = ScreenCaptureGeometry.previewDimensions(
                forSourceAspectRatio: sourceAspectRatio
            )
            configuration.width = dimensions.width
            configuration.height = dimensions.height
            if let sourceRect = ScreenCaptureGeometry.pickedSourceRect(request: .init(
                settings: settings,
                filter: pickedFilter
            )) {
                configuration.sourceRect = sourceRect
            }
        } else {
            let source = try await ScreenSourceLookup.resolve {
                let content = try await SCShareableContent.current
                return try ScreenCaptureGeometry.screenSource(for: settings, content: content)
            }
            filter = source.filter
            resolvedBinding = source.binding
            let screenSourceGeometry = source.geometry
            sourceAspectRatio = screenSourceGeometry.aspectRatio()
            let dimensions = ScreenCaptureGeometry.previewDimensions(forSourceAspectRatio: sourceAspectRatio)
            configuration.width = dimensions.width
            configuration.height = dimensions.height
            if let sourceRect = source.sourceRect {
                configuration.sourceRect = sourceRect
            }
        }

        let previewFrameRate = min(max(settings.framesPerSecond, 15), 60)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(previewFrameRate))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 4
        configuration.showsCursor = settings.includeCursor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.streamName = "BlitzRecorder Screen Preview"

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        stateLock.withLock {
            self.stream = stream
        }
        do {
            try await stream.startCapture()
        } catch {
            stateLock.withLock {
                if self.stream === stream {
                    self.stream = nil
                }
            }
            self.frameHandler = nil
            throw error
        }
        let startWasCancelled = stateLock.withLock { self.stream !== stream }
        if startWasCancelled {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        return resolvedBinding
    }

    func stop() async throws {
        let stream = stateLock.withLock {
            let stream = self.stream
            self.stream = nil
            return stream
        }
        frameHandler = nil
        if let stream {
            try? await stream.stopCapture()
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              [.complete, .started].contains(sampleBuffer.screenCaptureFrameStatus),
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let now = DispatchTime.now()
        let minimumFrameInterval = 1_000_000_000 / UInt64(60)
        guard now.uptimeNanoseconds - lastFrameTime.uptimeNanoseconds > minimumFrameInterval else {
            return
        }
        lastFrameTime = now

        let frameSize = CGSize(width: CVPixelBufferGetWidth(imageBuffer), height: CVPixelBufferGetHeight(imageBuffer))
        let observation = ScreenContentRegion.observe(sampleBuffer, frameSize: frameSize)
        let contentRect = observation?.normalizedRect
        if !ScreenContentRegion.isSameRect(contentRect, lastContentRect) {
            lastContentRect = contentRect
            layoutLog.notice("preview picture \(contentRect.map { "\($0)" } ?? "fills frame", privacy: .public) content=\(observation.map { "\($0.reportedContentRect)" } ?? "none", privacy: .public) frame=\(frameSize.width)x\(frameSize.height)")
        }
        let previewBuffer = contentRect.flatMap {
            pictureCropper.crop(.init(sampleBuffer: sampleBuffer, normalizedRect: $0))
        } ?? sampleBuffer
        let sourceAspectRatio: CGFloat
        let width: Int
        let height: Int
        if previewBuffer !== sampleBuffer, let cropped = CMSampleBufferGetImageBuffer(previewBuffer) {
            width = CVPixelBufferGetWidth(cropped)
            height = CVPixelBufferGetHeight(cropped)
            sourceAspectRatio = CGFloat(width) / CGFloat(max(1, height))
        } else {
            width = Int(frameSize.width)
            height = Int(frameSize.height)
            sourceAspectRatio = self.sourceAspectRatio
        }
        Task { @MainActor [weak self] in
            self?.frameHandler?(ScreenPreviewFrame(
                sampleBuffer: previewBuffer,
                width: width,
                height: height,
                sourceAspectRatio: sourceAspectRatio
            ))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedActiveStream = stateLock.withLock {
            guard self.stream === stream else { return false }
            self.stream = nil
            return true
        }
        guard stoppedActiveStream else { return }
        frameHandler = nil
        NSLog("Screen preview stopped: \(error.localizedDescription)")
        let failureHandler = failureHandler
        Task { @MainActor in
            failureHandler?(error)
        }
    }
}
