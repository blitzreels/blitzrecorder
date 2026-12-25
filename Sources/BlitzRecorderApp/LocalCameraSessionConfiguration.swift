import AVFoundation
import CoreMedia
import Foundation

struct LocalCameraDeviceConfigurationRequest {
    let device: AVCaptureDevice
    let fps: Int
    let logPrefix: String
    let sizeLimit: LocalCameraFormatSizeLimit
}

struct LocalCameraAttachRequest {
    let session: AVCaptureSession
    let device: AVCaptureDevice
    let fps: Int
    let sizeLimit: LocalCameraFormatSizeLimit
}

struct LocalCameraBestFormatRequest {
    let device: AVCaptureDevice
    let fps: Int
    let sizeLimit: LocalCameraFormatSizeLimit
}

enum LocalCameraFormatSizeLimit {
    case recording
    case cutoutPreview

    var width: Int32 { self == .recording ? 3840 : 1920 }
    var height: Int32 { self == .recording ? 2160 : 1080 }
}

enum LocalCameraSessionConfiguration {
    @discardableResult
    static func attachCamera(_ request: LocalCameraAttachRequest) throws -> Bool {
        let input = try AVCaptureDeviceInput(device: request.device)
        guard request.session.canAddInput(input) else { return false }
        request.session.addInput(input)
        applyPreset(.init(device: request.device, fps: request.fps, sizeLimit: request.sizeLimit), to: request.session)
        return true
    }

    /// Mirrors every video connection of the session, its preview layer's included.
    static func applyMirroring(_ mirrored: Bool, to session: AVCaptureSession) {
        session.connections.forEach { applyMirroring(mirrored, to: $0) }
    }

    static func applyMirroring(_ mirrored: Bool, to connection: AVCaptureConnection?) {
        guard let connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    static func holdBestFormat(_ request: LocalCameraDeviceConfigurationRequest) -> Bool {
        do {
            try request.device.lockForConfiguration()
        } catch {
            NSLog("\(request.logPrefix) camera configuration failed: \(error.localizedDescription)")
            return false
        }
        applyBestFormat(request)
        return true
    }

    @discardableResult
    static func restoreBestFormat(_ request: LocalCameraDeviceConfigurationRequest) -> Bool {
        guard needsFormatConfiguration(request) else { return false }
        guard holdBestFormat(request) else { return false }
        request.device.unlockForConfiguration()
        return true
    }

    static func needsFormatConfiguration(_ request: LocalCameraDeviceConfigurationRequest) -> Bool {
        guard let wanted = bestFormat(.init(
            device: request.device, fps: request.fps, sizeLimit: request.sizeLimit
        )) else { return false }
        if wanted != request.device.activeFormat { return true }
        guard let duration = frameDuration(.init(format: wanted, fps: request.fps)) else { return false }
        let currentMin = request.device.activeVideoMinFrameDuration
        guard currentMin.isNumeric else { return false }
        if shouldForceFrameDuration(for: request.device) {
            return abs(currentMin.seconds - duration.seconds) > 0.002
        }
        if request.device.isContinuityCamera {
            return continuityFrameDurationNeedsUpdate(
                currentMin: currentMin,
                targetDuration: duration,
                fps: request.fps
            )
        }
        return false
    }

    static func bestFormat(_ request: LocalCameraBestFormatRequest) -> AVCaptureDevice.Format? {
        let withinLimit = request.device.formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dimensions.width <= request.sizeLimit.width && dimensions.height <= request.sizeLimit.height
        }
        let pool = withinLimit.isEmpty ? request.device.formats : withinLimit
        let reachingRate = pool.filter { format in
            format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate + 0.5 >= Double(request.fps) }
        }
        let candidates = reachingRate.isEmpty ? pool : reachingRate
        return candidates.min {
            cameraFormatSortKey($0, targetFPS: request.fps) < cameraFormatSortKey($1, targetFPS: request.fps)
        }
    }

    private static func applyPreset(_ request: LocalCameraBestFormatRequest, to session: AVCaptureSession) {
        let preset = bestFormat(request).flatMap(sessionPreset(matching:)) ?? .high
        session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
    }

    private static func sessionPreset(matching format: AVCaptureDevice.Format) -> AVCaptureSession.Preset? {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        switch (dimensions.width, dimensions.height) {
        case (3840, 2160): return .hd4K3840x2160
        case (1920, 1080): return .hd1920x1080
        case (1280, 720): return .hd1280x720
        case (960, 540): return .qHD960x540
        case (640, 480): return .vga640x480
        default: return nil
        }
    }

    static func selectedCamera(settings: RecordingSettings, fallbackToDefault: Bool = true) -> AVCaptureDevice? {
        if let selectedCameraID = settings.selectedCameraID,
           let device = AVCaptureDevice(uniqueID: selectedCameraID),
           CaptureDeviceCatalog.isCameraInput(device) {
            return device
        }
        return fallbackToDefault ? CaptureDeviceCatalog.defaultCamera() : nil
    }

    /// Needs the device lock.
    private static func applyBestFormat(_ request: LocalCameraDeviceConfigurationRequest) {
        let bestRequest = LocalCameraBestFormatRequest(device: request.device, fps: request.fps, sizeLimit: request.sizeLimit)
        if let format = bestFormat(bestRequest) {
            request.device.activeFormat = format
        }
        guard let duration = frameDuration(.init(format: request.device.activeFormat, fps: request.fps)) else { return }
        if shouldForceFrameDuration(for: request.device) {
            request.device.activeVideoMinFrameDuration = duration
            request.device.activeVideoMaxFrameDuration = duration
            return
        }
        guard request.device.isContinuityCamera,
              continuityFrameDurationNeedsUpdate(
                currentMin: request.device.activeVideoMinFrameDuration,
                targetDuration: duration,
                fps: request.fps
              ) else { return }
        applyContinuityFrameDurationCap(device: request.device, targetDuration: duration)
    }

    /// Continuity Camera can run up to 60 fps on its own; cap its minimum frame duration when filming below 60 fps
    /// (and release the cap if switching up to 60 fps), while keeping its max frame duration wide enough for low light.
    private static func applyContinuityFrameDurationCap(device: AVCaptureDevice, targetDuration: CMTime) {
        let currentMax = device.activeVideoMaxFrameDuration
        if currentMax.isNumeric, CMTimeCompare(currentMax, targetDuration) < 0 {
            let matchingMax = device.activeFormat.videoSupportedFrameRateRanges
                .first {
                    CMTimeCompare($0.minFrameDuration, targetDuration) <= 0
                        && CMTimeCompare(targetDuration, $0.maxFrameDuration) <= 0
                }?
                .maxFrameDuration
            device.activeVideoMaxFrameDuration = matchingMax ?? targetDuration
        }
        device.activeVideoMinFrameDuration = targetDuration
    }

    static func continuityFrameDurationNeedsUpdate(
        currentMin: CMTime,
        targetDuration: CMTime,
        fps: Int
    ) -> Bool {
        guard targetDuration.isNumeric else { return false }
        if fps < 60 {
            // Cap the frame rate so Continuity Camera cannot burst at 60 fps during a 24/30 fps take.
            guard currentMin.isNumeric else { return true }
            return targetDuration.seconds - currentMin.seconds > 0.002
        }
        // At 60 fps, do not throttle; only lift an earlier slower cap.
        guard currentMin.isNumeric else { return false }
        return currentMin.seconds - targetDuration.seconds > 0.002
    }

    private struct FrameDurationRequest {
        let format: AVCaptureDevice.Format
        let fps: Int
    }

    private static func frameDuration(_ request: FrameDurationRequest) -> CMTime? {
        let wanted = Double(request.fps)
        let ranges = request.format.videoSupportedFrameRateRanges
        if let match = ranges.first(where: { $0.minFrameRate - 0.5 <= wanted && $0.maxFrameRate + 0.5 >= wanted }) {
            if match.maxFrameRate - match.minFrameRate < 0.5 {
                return match.minFrameDuration
            }
            let requested = CMTime(value: 1, timescale: CMTimeScale(max(1, request.fps)))
            if CMTimeCompare(requested, match.minFrameDuration) < 0 { return match.minFrameDuration }
            if CMTimeCompare(requested, match.maxFrameDuration) > 0 { return match.maxFrameDuration }
            return requested
        }
        let slower = ranges.filter { $0.maxFrameRate < wanted }.max { $0.maxFrameRate < $1.maxFrameRate }
        return (slower ?? ranges.min { $0.minFrameRate < $1.minFrameRate })?.minFrameDuration
    }

    static func cameraSortKey(_ device: AVCaptureDevice) -> String {
        let priority: String
        if device.deviceType == .external, !device.isContinuityCamera {
            priority = "0"
        } else if device.deviceType == .builtInWideAngleCamera {
            priority = "1"
        } else if device.deviceType == .deskViewCamera {
            priority = "2"
        } else if device.isContinuityCamera {
            priority = "3"
        } else {
            priority = "4"
        }
        return "\(priority)-\(device.localizedName)"
    }

    static func cameraFormatSortKey(_ format: AVCaptureDevice.Format, targetFPS: Int = 30) -> String {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let maxRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        return cameraFormatSortKey(
            width: Int(dimensions.width),
            height: Int(dimensions.height),
            maxFrameRate: maxRate,
            targetFPS: targetFPS
        )
    }

    static func cameraFormatSortKey(
        width: Int,
        height: Int,
        maxFrameRate: Double,
        targetFPS: Int
    ) -> String {
        let safeWidth = max(1, width)
        let safeHeight = max(1, height)
        let aspect = Double(safeWidth) / Double(safeHeight)
        let aspectPenalty = Int((abs(aspect - Double(SceneLayout.cameraAspectRatio)) * 10_000).rounded())
        let areaRank = 10_000_000 - min(9_999_999, safeWidth * safeHeight)
        let wanted = Double(targetFPS)
        let ratePenalty: Int
        if maxFrameRate + 0.5 >= wanted {
            ratePenalty = min(999_999, max(0, Int(((maxFrameRate - wanted) * 100).rounded())))
        } else {
            ratePenalty = 500_000 + min(499_999, max(0, Int(((wanted - maxFrameRate) * 100).rounded())))
        }
        return String(format: "%06d-%08d-%06d", aspectPenalty, areaRank, ratePenalty)
    }

    /// USB cameras often default to 25 fps; ask for the take's rate when the format offers it. Continuity Camera
    /// uses a ceiling on `activeVideoMinFrameDuration` instead so auto-exposure can still slow down in low light.
    private static func shouldForceFrameDuration(for device: AVCaptureDevice) -> Bool {
        device.deviceType == .builtInWideAngleCamera || (device.deviceType == .external && !device.isContinuityCamera)
    }
}
