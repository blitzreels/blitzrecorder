@preconcurrency import AVFoundation
import BlitzRecorderCore
import CoreGraphics
import CoreVideo
import Foundation
import Photos
import UIKit

struct StandaloneClipMetadata: Codable, Equatable, Sendable {
    var isStandalone: Bool
    var markedMomentsSeconds: [Double]
    var resolutionLabel: String?
    var frameRate: Int?

    init(
        isStandalone: Bool = true,
        markedMomentsSeconds: [Double] = [],
        resolutionLabel: String? = nil,
        frameRate: Int? = nil
    ) {
        self.isStandalone = isStandalone
        self.markedMomentsSeconds = markedMomentsSeconds
        self.resolutionLabel = resolutionLabel
        self.frameRate = frameRate
    }
}

enum StandaloneClipMetadataStore {
    struct WriteRequest {
        let clipURL: URL
        let metadata: StandaloneClipMetadata
    }

    static func sidecarURL(for clipURL: URL) -> URL {
        clipURL.deletingPathExtension().appendingPathExtension("meta.json")
    }

    static func read(for clipURL: URL) -> StandaloneClipMetadata? {
        let url = sidecarURL(for: clipURL)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StandaloneClipMetadata.self, from: data)
    }

    static func write(_ request: WriteRequest) {
        let url = sidecarURL(for: request.clipURL)
        guard let data = try? JSONEncoder().encode(request.metadata) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func remove(for clipURL: URL) {
        try? FileManager.default.removeItem(at: sidecarURL(for: clipURL))
    }
}

enum StandaloneFramingGuide: String, CaseIterable, Codable, Equatable, Identifiable {
    case off
    case vertical9x16
    case widescreen16x9
    case square1x1

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .vertical9x16: return "9:16"
        case .widescreen16x9: return "16:9"
        case .square1x1: return "1:1"
        }
    }

    var targetAspectRatio: CGFloat? {
        switch self {
        case .off: return nil
        case .vertical9x16: return 9.0 / 16.0
        case .widescreen16x9: return 16.0 / 9.0
        case .square1x1: return 1.0
        }
    }

    func normalizedCropRect(for containerSize: CGSize) -> RemoteCameraNormalizedRect? {
        guard let target = targetAspectRatio,
              containerSize.width > 1,
              containerSize.height > 1 else {
            return nil
        }
        let containerAspect = containerSize.width / containerSize.height
        let insetScale: CGFloat = 0.92
        let widthFraction: CGFloat
        let heightFraction: CGFloat
        if containerAspect > target {
            heightFraction = insetScale
            widthFraction = insetScale * (target / containerAspect)
        } else {
            widthFraction = insetScale
            heightFraction = insetScale * (containerAspect / target)
        }
        return RemoteCameraNormalizedRect(
            x: Double((1.0 - widthFraction) / 2.0),
            y: Double((1.0 - heightFraction) / 2.0),
            width: Double(widthFraction),
            height: Double(heightFraction)
        )
    }
}

enum StandaloneResolutionPreset: String, CaseIterable, Codable, Equatable, Identifiable {
    case uhd4K
    case hd1080

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .uhd4K: return "4K"
        case .hd1080: return "1080p"
        }
    }

    var minimumShortSide: Int {
        switch self {
        case .uhd4K: return 2160
        case .hd1080: return 1080
        }
    }
}

enum StandaloneTeleprompterSpeed: String, CaseIterable, Codable, Equatable, Identifiable {
    case slow
    case medium
    case fast

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .slow: return "Slow"
        case .medium: return "Medium"
        case .fast: return "Fast"
        }
    }

    var pointsPerSecond: Double {
        switch self {
        case .slow: return 18
        case .medium: return 30
        case .fast: return 46
        }
    }
}

struct StandaloneTeleprompterSettings: Codable, Equatable {
    static let sampleScript = """
    Hook: Most creators lose half their energy looking down at notes instead of into the lens.

    1. Keep your script right under the camera so your eyes stay locked on the viewer.
    2. Tap Mark Moment whenever you nail a take or want a clean cut point later.
    3. Save straight to Photos, share anywhere, or sync wirelessly with BlitzRecorder on Mac.
    """

    var isEnabled: Bool
    var scriptText: String
    var size: RemoteCameraTeleprompterSize
    var autoScrollOnRecord: Bool
    var speed: StandaloneTeleprompterSpeed

    init(
        isEnabled: Bool = false,
        scriptText: String = "",
        size: RemoteCameraTeleprompterSize = .regular,
        autoScrollOnRecord: Bool = true,
        speed: StandaloneTeleprompterSpeed = .medium
    ) {
        self.isEnabled = isEnabled
        self.scriptText = scriptText
        self.size = size
        self.autoScrollOnRecord = autoScrollOnRecord
        self.speed = speed
    }

    var trimmedText: String {
        scriptText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CameraPhotoLibraryExporter {
    enum ExportError: LocalizedError {
        case permissionDenied
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Allow Photo Library access in Settings to save clips to Photos."
            case .saveFailed:
                return "Could not save this clip to Photos."
            }
        }
    }

    static func saveVideoToPhotos(at fileURL: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            guard PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL) != nil else {
                return
            }
        }
    }
}

#if targetEnvironment(simulator)
enum SimulatorSampleClipWriter {
    struct Request {
        let outputURL: URL
        let durationSeconds: Double
        let width: Int
        let height: Int
        let frameRate: Int
    }

    static func writeClip(_ request: Request) async throws {
        try? FileManager.default.removeItem(at: request.outputURL)
        let writer = try AVAssetWriter(outputURL: request.outputURL, fileType: .mov)
        let width = max(640, request.width)
        let height = max(360, request.height)
        let fps = max(24, min(60, request.frameRate))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: attributes
        )
        guard writer.canAdd(input) else { return }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(fps * 2, min(fps * 18, Int((max(1.5, request.durationSeconds) * Double(fps)).rounded())))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let sampleName = width >= height ? "creator_landscape.jpg" : "creator_vertical.jpg"
        let sampleCGImage = (UIImage(contentsOfFile: "/private/tmp/blitz-sim-studio/\(sampleName)")
            ?? UIImage(contentsOfFile: "/tmp/blitz-sim-studio/\(sampleName)"))?.cgImage

        var cachedSampleBuffer: CVPixelBuffer?
        if let sampleCGImage,
           let pool = adaptor.pixelBufferPool {
            var proto: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBuffer(nil, pool, &proto) == kCVReturnSuccess,
               let buf = proto {
                CVPixelBufferLockBaseAddress(buf, [])
                if let base = CVPixelBufferGetBaseAddress(buf),
                   let context = CGContext(
                       data: base,
                       width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                       space: colorSpace,
                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                   ) {
                    let imgW = CGFloat(sampleCGImage.width)
                    let imgH = CGFloat(sampleCGImage.height)
                    let scale = max(CGFloat(width) / imgW, CGFloat(height) / imgH)
                    let drawW = imgW * scale
                    let drawH = imgH * scale
                    let drawRect = CGRect(
                        x: (CGFloat(width) - drawW) * 0.5,
                        y: (CGFloat(height) - drawH) * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    context.draw(sampleCGImage, in: drawRect)
                    cachedSampleBuffer = buf
                }
                CVPixelBufferUnlockBaseAddress(buf, [])
            }
        }

        for frameIndex in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            if let cachedSampleBuffer {
                let presentationTime = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
                adaptor.append(cachedSampleBuffer, withPresentationTime: presentationTime)
                continue
            }
            var pixelBuffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                  let buffer = pixelBuffer else {
                continue
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                if let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) {
                    let progress = CGFloat(frameIndex) / CGFloat(max(1, totalFrames - 1))
                    if let sampleCGImage {
                        let imgW = CGFloat(sampleCGImage.width)
                        let imgH = CGFloat(sampleCGImage.height)
                        let scale = max(CGFloat(width) / imgW, CGFloat(height) / imgH) * (1.0 + 0.012 * sin(progress * .pi))
                        let drawW = imgW * scale
                        let drawH = imgH * scale
                        let drawRect = CGRect(
                            x: (CGFloat(width) - drawW) * 0.5,
                            y: (CGFloat(height) - drawH) * 0.5,
                            width: drawW,
                            height: drawH
                        )
                        context.draw(sampleCGImage, in: drawRect)
                    } else {
                        let colors = [
                            CGColor(srgbRed: 0.05, green: 0.14 + 0.06 * progress, blue: 0.16, alpha: 1),
                            CGColor(srgbRed: 0.07, green: 0.08, blue: 0.14 + 0.08 * progress, alpha: 1),
                            CGColor(srgbRed: 0.03, green: 0.04, blue: 0.06, alpha: 1)
                        ] as CFArray
                        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 0.52, 1]) {
                            context.drawLinearGradient(
                                gradient,
                                start: CGPoint(x: 0, y: CGFloat(height)),
                                end: CGPoint(x: CGFloat(width), y: 0),
                                options: []
                            )
                        }
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let presentationTime = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
            adaptor.append(buffer, withPresentationTime: presentationTime)
        }

        input.markAsFinished()
        await writer.finishWriting()
    }
}
#endif
