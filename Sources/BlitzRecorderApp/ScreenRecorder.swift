import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "recorder.screen")
    private let failureLock = NSLock()
    private var stream: SCStream?
    private var writer: VideoFileWriter?
    private var clockSlip = CaptureClockSlipDetector()
    private var trackName = "screen"
    private var trackURL: URL?
    private var trackTimelineStart: CMTime?
    private var settings: RecordingSettings?
    private var currentDisplay: SCDisplay?
    private var currentPickedFilter: SCContentFilter?
    private var currentDimensions: (width: Int, height: Int)?
    private var currentZoom: CGFloat = 1.0
    private var currentSourceRect = CGRect.zero
    private var streamBackgroundColor: CGColor?
    private var streamError: Error?
    private var intentionallyStoppedStream: SCStream?
    private var startupContinuation: CheckedContinuation<Void, Error>?
    private var startupTimeoutTask: Task<Void, Never>?
    private var hasProducedStartupFrame = false
    private var hasReportedActiveFailure = false
    private var hasLostSource = false
    var onPreviewFrame: ScreenPreviewer.FrameHandler?
    /// The part of the written frames that holds the picture changed (nil = all of it); see `ScreenContentRegion`.
    var onRecordedPictureChange: (@MainActor (ScreenContentRegion.RecordedPicture) -> Void)?
    private var lastPreviewTime: UInt64 = 0
    private var contentObservation: ScreenContentRegion.Observation?
    private let pictureCropper = ScreenPictureCropper()

    var failureHandler: (@MainActor (Error) -> Void)?

    var activeScreenCaptureStream: SCStream? {
        stream
    }

    var cursorCaptureFrame: CGRect? {
        guard let display = currentDisplay, currentPickedFilter == nil,
              display.width > 0, display.height > 0, !currentSourceRect.isEmpty else { return nil }
        let frame = display.frame
        return CGRect(
            x: frame.minX + currentSourceRect.minX / CGFloat(display.width) * frame.width,
            y: frame.minY + currentSourceRect.minY / CGFloat(display.height) * frame.height,
            width: currentSourceRect.width / CGFloat(display.width) * frame.width,
            height: currentSourceRect.height / CGFloat(display.height) * frame.height)
    }

    func start(
        url: URL,
        settings: RecordingSettings,
        filter pickedFilter: SCContentFilter?,
        timelineStartTime: CMTime? = nil
    ) async throws {
        self.settings = settings
        currentZoom = 1.0
        streamError = nil
        intentionallyStoppedStream = nil
        failureLock.withLock {
            hasProducedStartupFrame = false
            hasReportedActiveFailure = false
            hasLostSource = false
        }

        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
        let dimensions: (width: Int, height: Int)

        if let pickedFilter {
            let pickedFilter = await ScreenCaptureGeometry.applyingRecorderVisibility(.init(
                filter: pickedFilter, includesRecorderUI: settings.includesRecorderUI))
            filter = pickedFilter
            currentPickedFilter = pickedFilter
            currentDisplay = nil
            let screenSourceGeometry = ScreenCaptureGeometry.screenSourceGeometry(for: settings, pickedFilter: pickedFilter)
            dimensions = ScreenCaptureGeometry.screenCaptureDimensions(
                for: settings,
                sourceAspectRatio: screenSourceGeometry.aspectRatio()
            )
            configuration = streamConfigurationForPickedContent(settings: settings, filter: pickedFilter)
        } else {
            currentPickedFilter = nil
            let source = try await ScreenSourceLookup.resolve {
                let content = try await SCShareableContent.current
                return try ScreenCaptureGeometry.screenSource(for: settings, content: content)
            }
            currentDisplay = source.display
            dimensions = ScreenCaptureGeometry.screenCaptureDimensions(
                for: settings,
                sourceAspectRatio: source.geometry.aspectRatio()
            )
            filter = source.filter
            configuration = streamConfiguration(
                settings: settings,
                screenSourceGeometry: source.geometry,
                sourceRect: source.sourceRect
            )
        }
        currentDimensions = dimensions
        queue.sync {
            contentObservation = nil
            clockSlip = CaptureClockSlipDetector()
            trackName = url.lastPathComponent
            trackURL = url
            trackTimelineStart = timelineStartTime
        }

        writer = try VideoFileWriter(
            url: url,
            width: dimensions.width,
            height: dimensions.height,
            bitrate: settings.screenBitrate,
            fps: settings.framesPerSecond,
            outputFormat: settings.sourceVideoFormat,
            timelineStartTime: timelineStartTime
        )
        writer?.onFailure = { [weak self] error in
            self?.reportActiveFailureIfNeeded(error)
        }

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        try await waitForFirstScreenFrame()
    }

    func update(settings: RecordingSettings, filter pickedFilter: SCContentFilter?) async throws {
        self.settings = settings
        guard let stream else { return }
        let target = try await streamTarget(.init(settings: settings, pickedFilter: pickedFilter))
        if failureLock.withLock({ hasLostSource }) {
            try await restartStream(target)
            return
        }
        try await stream.updateContentFilter(target.filter)
        try await stream.updateConfiguration(target.configuration)
    }

    private struct StreamTarget {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
    }

    private struct StreamTargetRequest {
        let settings: RecordingSettings
        let pickedFilter: SCContentFilter?
    }

    private func streamTarget(_ request: StreamTargetRequest) async throws -> StreamTarget {
        let settings = request.settings
        let pickedFilter = request.pickedFilter
        if let pickedFilter {
            let pickedFilter = await ScreenCaptureGeometry.applyingRecorderVisibility(.init(
                filter: pickedFilter, includesRecorderUI: settings.includesRecorderUI))
            currentPickedFilter = pickedFilter
            currentDisplay = nil
            return StreamTarget(filter: pickedFilter, configuration: streamConfigurationForPickedContent(
                settings: settings,
                filter: pickedFilter,
                dimensions: currentDimensions
            ))
        }

        let source = try await ScreenSourceLookup.resolve {
            let content = try await SCShareableContent.current
            return try ScreenCaptureGeometry.screenSource(for: settings, content: content)
        }
        currentPickedFilter = nil
        currentDisplay = source.display
        return StreamTarget(filter: source.filter, configuration: streamConfiguration(
            settings: settings,
            screenSourceGeometry: source.geometry,
            sourceRect: source.sourceRect,
            dimensions: currentDimensions
        ))
    }

    /// A stream whose window closed cannot take a new filter, so a new stream writes on into the same file.
    private func restartStream(_ target: StreamTarget) async throws {
        let stream = SCStream(filter: target.filter, configuration: target.configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        failureLock.withLock { hasLostSource = false }
    }

    func pause() {
        writer?.pause()
    }

    func resume() {
        writer?.resume()
    }

    func stop() async throws -> MediaWriterCompletion {
        if let stream {
            intentionallyStoppedStream = stream
            try? await stream.stopCapture()
        }
        stream = nil
        let completion = try await writer?.finish() ?? .empty()
        writer = nil
        if let streamError {
            self.streamError = nil
            currentDimensions = nil
            let error = RecorderError.captureStreamStopped(streamError.localizedDescription)
            if completion.wroteMedia {
                throw CaptureSourceStopFailure(completion: completion, underlyingError: error)
            }
            throw error
        }
        currentDimensions = nil
        return completion
    }

    func zoomIn() {
        Task { await updateZoom(to: min(currentZoom + 0.25, 3.0)) }
    }

    func zoomOut() {
        Task { await updateZoom(to: max(currentZoom - 0.25, 1.0)) }
    }

    func resetZoom() {
        Task { await updateZoom(to: 1.0) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              [.complete, .started].contains(sampleBuffer.screenCaptureFrameStatus) else {
            return
        }
        let correction = clockSlip.correct(.init(
            sampleBuffer: sampleBuffer, arrivalTime: CMClockGetTime(CMClockGetHostTimeClock())
        ))
        if let line = correction.logLine(track: trackName) { CaptureLog.note(line) }
        if let slip = correction.slip, let trackURL {
            let start = trackTimelineStart.flatMap { $0.isNumeric ? $0.seconds : nil }
            TakeSyncJournal.record(.init(
                trackURL: trackURL, kind: .clockSlip, at: start.map { max(0, slip.presentationSeconds - $0) },
                seconds: slip.seconds, detail: nil
            ))
        }
        writer?.append(correction.sampleBuffer)
        let contentRect = noteContentRegion(sampleBuffer)
        publishPreviewFrame(sampleBuffer, contentRect: contentRect)
        completeStartup(.success(()))
    }

    private func noteContentRegion(_ sampleBuffer: CMSampleBuffer) -> CGRect? {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return contentObservation?.normalizedRect }
        let frameSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        guard let observation = ScreenContentRegion.observe(sampleBuffer, frameSize: frameSize) else {
            return contentObservation?.normalizedRect
        }
        let previous = contentObservation?.normalizedRect
        let changed = contentObservation == nil
            ? observation.normalizedRect != nil
            : !ScreenContentRegion.isSameRect(previous, observation.normalizedRect)
        contentObservation = observation
        if changed {
            let rect = observation.normalizedRect
            CaptureLog.note("\(trackName) picture \(rect.map { "\($0)" } ?? "fills frame") content=\(observation.reportedContentRect) frame=\(frameSize)")
            if let handler = onRecordedPictureChange {
                let picture = observation.picture
                Task { @MainActor in handler(picture) }
            }
        }
        return observation.normalizedRect
    }

    func publishPreviewFrame(_ sampleBuffer: CMSampleBuffer, contentRect: CGRect?) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now - lastPreviewTime >= 33_333_333, let handler = onPreviewFrame else { return }
        let previewBuffer = contentRect.flatMap {
            pictureCropper.crop(.init(sampleBuffer: sampleBuffer, normalizedRect: $0))
        } ?? sampleBuffer
        guard let buffer = CMSampleBufferGetImageBuffer(previewBuffer) else { return }
        lastPreviewTime = now
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let frame = ScreenPreviewFrame(sampleBuffer: previewBuffer, width: width, height: height,
            sourceAspectRatio: CGFloat(width) / CGFloat(max(1, height)))
        Task { @MainActor in handler(frame) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard stream !== intentionallyStoppedStream else { return }
        if ScreenSourceLost.matches(error), markSourceLostIfRecording() {
            CaptureLog.note("Screen source closed; recording continues: \(error.localizedDescription)")
            let failureHandler = failureHandler
            Task { @MainActor in failureHandler?(ScreenSourceLost()) }
            return
        }
        CaptureLog.note("Screen stream stopped: \(error.localizedDescription)")
        streamError = error
        let recorderError = RecorderError.captureStreamStopped(error.localizedDescription)
        completeStartup(.failure(recorderError))
        reportActiveFailureIfNeeded(recorderError)
    }

    private func markSourceLostIfRecording() -> Bool {
        failureLock.withLock {
            guard hasProducedStartupFrame, !hasReportedActiveFailure else { return false }
            hasLostSource = true
            return true
        }
    }

    private func waitForFirstScreenFrame() async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if self.failureLock.withLock({ self.hasProducedStartupFrame }) {
                    continuation.resume()
                    return
                }
                self.startupContinuation = continuation
                self.startupTimeoutTask?.cancel()
                self.startupTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    self?.queue.async {
                        self?.completeStartup(.failure(RecorderError.screenDidNotStart))
                    }
                }
            }
        }
    }

    private func completeStartup(_ result: Result<Void, Error>) {
        if case .success = result {
            failureLock.withLock {
                hasProducedStartupFrame = true
            }
        }
        guard let continuation = startupContinuation else { return }
        startupContinuation = nil
        startupTimeoutTask?.cancel()
        startupTimeoutTask = nil

        switch result {
        case .success:
            continuation.resume()
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func reportActiveFailureIfNeeded(_ error: Error) {
        failureLock.lock()
        guard hasProducedStartupFrame, !hasReportedActiveFailure else {
            failureLock.unlock()
            return
        }
        hasReportedActiveFailure = true
        failureLock.unlock()
        let failureHandler = failureHandler
        Task { @MainActor in
            failureHandler?(error)
        }
    }

    private func updateZoom(to target: CGFloat) async {
        guard let stream, let display = currentDisplay, let settings else { return }

        let start = currentZoom
        let steps = 12
        for step in 1...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let eased = 1 - pow(1 - progress, 3)
            let value = start + ((target - start) * eased)
            let configuration = streamConfiguration(for: display, settings: settings, zoom: value)
            try? await stream.updateConfiguration(configuration)
            try? await Task.sleep(nanoseconds: 12_000_000)
        }
        currentZoom = target
    }

    private func streamConfiguration(
        for display: SCDisplay,
        settings: RecordingSettings,
        zoom: CGFloat,
        dimensions fixedDimensions: (width: Int, height: Int)? = nil
    ) -> SCStreamConfiguration {
        let screenSourceGeometry = ScreenCaptureGeometry.screenSourceGeometry(for: settings, display: display)
        var sourceRect = screenSourceGeometry.sourceRect(in: CGRect(x: 0, y: 0, width: display.width, height: display.height))
        if zoom > 1 {
            let width = sourceRect.width / zoom
            let height = sourceRect.height / zoom
            sourceRect = CGRect(
                x: sourceRect.midX - width / 2,
                y: sourceRect.midY - height / 2,
                width: width,
                height: height
            )
        }
        currentSourceRect = sourceRect

        return streamConfiguration(
            settings: settings,
            screenSourceGeometry: screenSourceGeometry,
            sourceRect: sourceRect,
            dimensions: fixedDimensions
        )
    }

    private func streamConfiguration(
        settings: RecordingSettings,
        screenSourceGeometry: ScreenSourceGeometry,
        sourceRect: CGRect?,
        dimensions fixedDimensions: (width: Int, height: Int)? = nil
    ) -> SCStreamConfiguration {
        let dimensions = fixedDimensions ?? ScreenCaptureGeometry.screenCaptureDimensions(
            for: settings,
            sourceAspectRatio: screenSourceGeometry.aspectRatio()
        )
        currentSourceRect = sourceRect ?? .zero

        let configuration = SCStreamConfiguration()
        configuration.width = dimensions.width
        configuration.height = dimensions.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.queueDepth = 6
        configuration.showsCursor = settings.includeCursor
            && !CursorCapturePolicy.rendersCursor(.init(settings: settings, filter: nil))
        if #available(macOS 15.0, *) {
            configuration.showMouseClicks = configuration.showsCursor
        }
        configuration.capturesAudio = false
        if let sourceRect {
            configuration.sourceRect = sourceRect
        }
        let backgroundColor = settings.canvasBackgroundStyle.appearance.solidCGColor
        streamBackgroundColor = backgroundColor
        configuration.backgroundColor = backgroundColor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.streamName = "BlitzRecorder Screen"
        return configuration
    }

    private func streamConfigurationForPickedContent(
        settings: RecordingSettings,
        filter: SCContentFilter,
        dimensions fixedDimensions: (width: Int, height: Int)? = nil
    ) -> SCStreamConfiguration {
        let screenSourceGeometry = ScreenCaptureGeometry.screenSourceGeometry(for: settings, pickedFilter: filter)
        let dimensions = fixedDimensions ?? ScreenCaptureGeometry.screenCaptureDimensions(
            for: settings,
            sourceAspectRatio: screenSourceGeometry.aspectRatio()
        )
        let configuration = SCStreamConfiguration()
        configuration.width = dimensions.width
        configuration.height = dimensions.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.queueDepth = 6
        configuration.showsCursor = settings.includeCursor
            && !CursorCapturePolicy.rendersCursor(.init(settings: settings, filter: filter))
        if #available(macOS 15.0, *) {
            configuration.showMouseClicks = configuration.showsCursor
        }
        configuration.capturesAudio = false
        if let sourceRect = ScreenCaptureGeometry.pickedSourceRect(request: .init(
            settings: settings,
            filter: filter
        )) {
            configuration.sourceRect = sourceRect
        }
        let backgroundColor = settings.canvasBackgroundStyle.appearance.solidCGColor
        streamBackgroundColor = backgroundColor
        configuration.backgroundColor = backgroundColor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.streamName = "BlitzRecorder Picked Screen"
        return configuration
    }
}
