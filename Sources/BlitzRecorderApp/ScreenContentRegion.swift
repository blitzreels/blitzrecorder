import CoreGraphics
import CoreImage
import CoreMedia
import ScreenCaptureKit

/// Where the screen picture sits in a recorded screen frame. A take's screen frames keep the size they started
/// with, so a window resized during the take, for example to fit a new scene, no longer has the frame's shape:
/// ScreenCaptureKit draws it at the frame's top-left corner and fills the rest with the background color.
enum ScreenContentRegion {
    static let tolerance: CGFloat = 0.01

    struct FitRequest {
        let frameSize: CGSize
        let contentAspectRatio: CGFloat
    }

    /// The picture's rect in the frame, normalized with y from the top; nil when the picture fills the frame.
    static func normalizedRect(_ request: FitRequest) -> CGRect? {
        let frame = request.frameSize
        guard frame.width > 0, frame.height > 0, request.contentAspectRatio > 0 else { return nil }
        let frameAspectRatio = frame.width / frame.height
        guard abs(request.contentAspectRatio / frameAspectRatio - 1) > tolerance else { return nil }
        if request.contentAspectRatio < frameAspectRatio {
            return CGRect(x: 0, y: 0, width: request.contentAspectRatio / frameAspectRatio, height: 1)
        }
        return CGRect(x: 0, y: 0, width: 1, height: frameAspectRatio / request.contentAspectRatio)
    }

    struct Observation: Equatable {
        let normalizedRect: CGRect?
        let reportedContentRect: CGRect

        var picture: RecordedPicture {
            RecordedPicture(
                normalizedRect: normalizedRect,
                aspectRatio: reportedContentRect.width / reportedContentRect.height
            )
        }
    }

    /// What a take's screen frames show: where the picture sits and its shape.
    struct RecordedPicture: Equatable {
        let normalizedRect: CGRect?
        let aspectRatio: CGFloat
    }

    static func observe(_ sampleBuffer: CMSampleBuffer, frameSize: CGSize) -> Observation? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let value = first[.contentRect],
              CFGetTypeID(value as CFTypeRef) == CFDictionaryGetTypeID(),
              let contentRect = CGRect(dictionaryRepresentation: value as! CFDictionary),
              contentRect.width > 0, contentRect.height > 0 else { return nil }
        let rawScale = (first[.scaleFactor] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
        let scaleFactor = rawScale.isFinite && rawScale > 0 ? rawScale : 1
        return Observation(
            normalizedRect: normalizedRect(.init(
                contentRect: contentRect, frameSize: frameSize, scaleFactor: scaleFactor
            )),
            reportedContentRect: contentRect
        )
    }

    struct ReportedRectRequest {
        let contentRect: CGRect
        let frameSize: CGSize
        var scaleFactor: CGFloat = 1
    }

    /// ScreenCaptureKit reports `SCStreamFrameInfo.contentRect` in points in the surface and `scaleFactor` as
    /// pixels per point (2 on Retina MacBooks, 1 on 1× displays). Convert to surface pixels before comparing
    /// against the CVPixelBuffer's pixel `frameSize`.
    static func normalizedRect(_ request: ReportedRectRequest) -> CGRect? {
        let frame = request.frameSize
        guard frame.width > 0, frame.height > 0 else { return nil }
        let scale = request.scaleFactor.isFinite && request.scaleFactor > 0 ? request.scaleFactor : 1
        let scaledRect = scale == 1 ? request.contentRect : CGRect(
            x: request.contentRect.minX * scale,
            y: request.contentRect.minY * scale,
            width: request.contentRect.width * scale,
            height: request.contentRect.height * scale
        )
        let rect: CGRect
        if fits(scaledRect, in: frame) {
            rect = scaledRect
        } else if scale != 1, fits(request.contentRect, in: frame) {
            rect = request.contentRect
        } else {
            return normalizedRect(FitRequest(
                frameSize: frame,
                contentAspectRatio: request.contentRect.width / request.contentRect.height
            ))
        }
        let normalized = CGRect(
            x: max(0, rect.minX / frame.width),
            y: max(0, rect.minY / frame.height),
            width: min(1, rect.width / frame.width),
            height: min(1, rect.height / frame.height)
        )
        let fillsFrame = normalized.minX < tolerance && normalized.minY < tolerance
            && normalized.maxX > 1 - tolerance && normalized.maxY > 1 - tolerance
        return fillsFrame ? nil : normalized
    }

    private static func fits(_ rect: CGRect, in frame: CGSize) -> Bool {
        rect.minX >= -1 && rect.minY >= -1 && rect.maxX <= frame.width + 1 && rect.maxY <= frame.height + 1
    }

    static func isSameRect(_ lhs: CGRect?, _ rhs: CGRect?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            let epsilon: CGFloat = 0.002
            return abs(lhs.minX - rhs.minX) < epsilon && abs(lhs.minY - rhs.minY) < epsilon
                && abs(lhs.width - rhs.width) < epsilon && abs(lhs.height - rhs.height) < epsilon
        default:
            return false
        }
    }

    static func aspectRatio(frameAspectRatio: CGFloat, normalizedRect: CGRect?) -> CGFloat {
        guard let normalizedRect, normalizedRect.width > 0, normalizedRect.height > 0 else { return frameAspectRatio }
        return frameAspectRatio * normalizedRect.width / normalizedRect.height
    }

    struct PixelRectRequest {
        let extent: CGRect
        let normalizedRect: CGRect
    }

    /// The picture's pixels in a Core Image extent (y from the bottom), rounded inward so no background shows.
    static func pixelRect(_ request: PixelRectRequest) -> CGRect {
        let extent = request.extent
        let rect = request.normalizedRect
        let minX = ceil(extent.minX + rect.minX * extent.width)
        let maxX = floor(extent.minX + rect.maxX * extent.width)
        let minY = ceil(extent.minY + (1 - rect.maxY) * extent.height)
        let maxY = floor(extent.minY + (1 - rect.minY) * extent.height)
        guard maxX > minX, maxY > minY else { return extent }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    struct CropRequest {
        let image: CIImage
        let normalizedRect: CGRect
    }

    /// The picture alone, moved to the origin.
    static func cropped(_ request: CropRequest) -> CIImage {
        let crop = pixelRect(.init(extent: request.image.extent, normalizedRect: request.normalizedRect))
        return request.image
            .cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }

    struct LayerFrameRequest {
        let contentFrame: CGRect
        let normalizedRect: CGRect?
    }

    /// The frame for a layer that shows the whole recorded frame so its picture lands on `contentFrame`
    /// (both in a y-from-the-top space).
    static func fullFrame(_ request: LayerFrameRequest) -> CGRect {
        guard let rect = request.normalizedRect, rect.width > 0, rect.height > 0 else { return request.contentFrame }
        let width = request.contentFrame.width / rect.width
        let height = request.contentFrame.height / rect.height
        return CGRect(
            x: request.contentFrame.minX - rect.minX * width,
            y: request.contentFrame.minY - rect.minY * height,
            width: width,
            height: height
        )
    }
}
