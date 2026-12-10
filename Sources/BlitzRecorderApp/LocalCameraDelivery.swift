import AVFoundation
import CoreMedia
import Foundation

struct LocalCameraDeliveryRequest {
    let device: AVCaptureDevice
    let pictureSize: CGSize
    let sourceSize: CGSize
    let fps: Int
}

struct LocalCameraDeliveryShortfall: Equatable {
    let cameraName: String
    let pictureSize: CGSize
    let bestSize: CGSize
    let sourceSize: CGSize

    var title: String {
        "Picture \(Self.label(pictureSize)) · below \(Self.label(bestSize))"
    }

    var detail: String {
        if sourceSize != pictureSize {
            return "Incoming frame: \(Self.label(sourceSize)). Usable picture after removing black bars: "
                + "\(Self.label(pictureSize)). Camera format available: \(Self.label(bestSize))."
        }
        return "Incoming frame: \(Self.label(sourceSize)). Camera format available: \(Self.label(bestSize)). "
            + "Open Camera controls to check the connection."
    }

    var recordingWarning: String {
        "\(cameraName) recorded at \(Self.label(pictureSize)), lower than its best \(Self.label(bestSize))."
    }

    private static func label(_ size: CGSize) -> String {
        "\(Int(size.width))×\(Int(size.height))"
    }
}

enum LocalCameraDelivery {
    private static let acceptedAreaShare = 0.6

    static func shortfall(_ request: LocalCameraDeliveryRequest) -> LocalCameraDeliveryShortfall? {
        guard let best = LocalCameraSessionConfiguration.bestFormat(.init(
            device: request.device,
            fps: request.fps,
            sizeLimit: .recording
        )) else { return nil }
        let dimensions = CMVideoFormatDescriptionGetDimensions(best.formatDescription)
        let bestSize = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        let bestArea = bestSize.width * bestSize.height
        let pictureArea = request.pictureSize.width * request.pictureSize.height
        guard bestArea > 0, pictureArea / bestArea < acceptedAreaShare else { return nil }
        return LocalCameraDeliveryShortfall(
            cameraName: CameraOptionName.plain(request.device.localizedName),
            pictureSize: request.pictureSize,
            bestSize: bestSize,
            sourceSize: request.sourceSize
        )
    }
}


struct LocalCameraFrameHealthIssue: Codable, Equatable, Sendable {
    let cameraName: String
    let isContinuityCamera: Bool
    let actualFPS: Double
    let expectedFPS: Int
    let stallCount: Int

    var title: String {
        "Dropping frames · \(Int(actualFPS.rounded())) of \(expectedFPS) fps"
    }

    var detail: String {
        if isContinuityCamera {
            return "\(cameraName) is delivering \(Int(actualFPS.rounded())) fps instead of \(expectedFPS) fps "
                + "(\(stallCount) stalls). Check your USB-C cable or switch to the BlitzRecorder Camera iPhone app."
        }
        return "\(cameraName) is delivering \(Int(actualFPS.rounded())) fps instead of \(expectedFPS) fps "
            + "(\(stallCount) stalls). Check the camera cable or USB port."
    }

    var recordingWarning: String {
        if isContinuityCamera {
            return "\(cameraName) is dropping frames (\(Int(actualFPS.rounded())) of \(expectedFPS) fps). "
                + "Check your USB-C cable or use BlitzRecorder Camera on your iPhone."
        }
        return "\(cameraName) is dropping frames (\(Int(actualFPS.rounded())) of \(expectedFPS) fps)."
    }
}

/// Tracks rolling delivered frame rate and frame stalls so a choppy Continuity or USB camera is flagged within
/// seconds rather than after finishing a take.
struct LocalCameraFrameHealthMonitor {
    static let windowSeconds: Double = 4.0
    static let minimumWarmupSeconds: Double = 2.5
    static let stallThresholdSeconds: Double = 0.25
    static let minimumHealthyRateShare: Double = 0.70
    static let stallCountTrigger: Int = 3

    struct Context {
        let cameraName: String
        let isContinuityCamera: Bool
        let expectedFPS: Int
    }

    private var frameTimes: [Double] = []
    private var stallTimes: [Double] = []
    private var lastFrameTime: Double?

    mutating func reset() {
        frameTimes.removeAll(keepingCapacity: true)
        stallTimes.removeAll(keepingCapacity: true)
        lastFrameTime = nil
    }

    @discardableResult
    mutating func recordFrame(at seconds: Double, context: Context) -> LocalCameraFrameHealthIssue? {
        guard seconds.isFinite else { return nil }
        if let lastFrameTime, seconds - lastFrameTime > Self.stallThresholdSeconds {
            stallTimes.append(seconds)
        }
        lastFrameTime = seconds
        frameTimes.append(seconds)

        let cutoff = seconds - Self.windowSeconds
        while let first = frameTimes.first, first < cutoff {
            frameTimes.removeFirst()
        }
        while let first = stallTimes.first, first < cutoff {
            stallTimes.removeFirst()
        }

        guard let oldest = frameTimes.first else { return nil }
        let span = seconds - oldest
        guard span >= Self.minimumWarmupSeconds, frameTimes.count >= 2 else { return nil }

        let actualFPS = Double(frameTimes.count - 1) / span
        let targetFPS = max(1, context.expectedFPS)
        let isLowRate = actualFPS < Double(targetFPS) * Self.minimumHealthyRateShare
        let hasFrequentStalls = stallTimes.count >= Self.stallCountTrigger
        guard isLowRate || hasFrequentStalls else { return nil }

        return LocalCameraFrameHealthIssue(
            cameraName: CameraOptionName.plain(context.cameraName),
            isContinuityCamera: context.isContinuityCamera,
            actualFPS: actualFPS,
            expectedFPS: targetFPS,
            stallCount: stallTimes.count
        )
    }
}

struct ContinuityCameraEffectsSnapshot: Equatable, Sendable {
    let activeEffects: [String]

    var summary: String? {
        activeEffects.isEmpty ? nil : activeEffects.joined(separator: " · ")
    }

    static func current(for device: AVCaptureDevice) -> Self? {
        guard device.isContinuityCamera else { return nil }
        var active: [String] = []
        if AVCaptureDevice.isCenterStageEnabled { active.append("Center Stage") }
        if AVCaptureDevice.isPortraitEffectEnabled { active.append("Portrait") }
        if AVCaptureDevice.isStudioLightEnabled { active.append("Studio Light") }
        if #available(macOS 15.0, *), AVCaptureDevice.isBackgroundReplacementEnabled {
            active.append("Background")
        }
        return ContinuityCameraEffectsSnapshot(activeEffects: active)
    }
}

struct CameraDeliverySnapshot: Codable, Equatable, Sendable {
    let cameraName: String
    let sourceSize: CGSize
    let pictureSize: CGSize
    let activeFormatSize: CGSize
    let requestedFPS: Int
    let sampleTime: Double
    let frameHealthIssue: LocalCameraFrameHealthIssue?

    init(
        cameraName: String,
        sourceSize: CGSize,
        pictureSize: CGSize,
        activeFormatSize: CGSize,
        requestedFPS: Int,
        sampleTime: Double,
        frameHealthIssue: LocalCameraFrameHealthIssue? = nil
    ) {
        self.cameraName = cameraName
        self.sourceSize = sourceSize
        self.pictureSize = pictureSize
        self.activeFormatSize = activeFormatSize
        self.requestedFPS = requestedFPS
        self.sampleTime = sampleTime
        self.frameHealthIssue = frameHealthIssue
    }

    static func label(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height))" }
}


struct CameraPreviewFormatRecovery {
    struct Request {
        let now: TimeInterval
        let sourceSize: CGSize
        let expectedSize: CGSize
        let needsFormatRestore: Bool

        init(now: TimeInterval, sourceSize: CGSize, expectedSize: CGSize, needsFormatRestore: Bool = false) {
            self.now = now
            self.sourceSize = sourceSize
            self.expectedSize = expectedSize
            self.needsFormatRestore = needsFormatRestore
        }
    }

    private let deadline: TimeInterval
    private var nextCheck: TimeInterval
    private var attempts = 0

    init(startedAt: TimeInterval) {
        deadline = startedAt + 6
        nextCheck = startedAt + 0.5
    }

    func isComplete(at now: TimeInterval) -> Bool { now > deadline || attempts >= 3 }

    func isReady(at now: TimeInterval) -> Bool { now >= nextCheck && !isComplete(at: now) }

    mutating func shouldRestore(_ request: Request) -> Bool {
        guard isReady(at: request.now) else { return false }
        nextCheck = request.now + 1
        guard request.sourceSize != request.expectedSize || request.needsFormatRestore else { return false }
        attempts += 1
        return true
    }
}
