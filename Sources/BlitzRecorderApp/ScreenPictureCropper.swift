import CoreImage
import CoreMedia
import CoreVideo

/// Copies the picture out of a screen frame whose picture fills only part of it, for the live preview.
final class ScreenPictureCropper {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var poolFormat: OSType = 0

    struct Request {
        let sampleBuffer: CMSampleBuffer
        let normalizedRect: CGRect
    }

    func crop(_ request: Request) -> CMSampleBuffer? {
        guard let source = CMSampleBufferGetImageBuffer(request.sampleBuffer) else { return nil }
        let image = CIImage(cvPixelBuffer: source)
        let crop = ScreenContentRegion.pixelRect(.init(extent: image.extent, normalizedRect: request.normalizedRect))
        let width = Int(crop.width) & ~1
        let height = Int(crop.height) & ~1
        guard width > 1, height > 1,
              let output = pixelBuffer(.init(
                width: width, height: height, format: CVPixelBufferGetPixelFormatType(source)
              )) else { return nil }
        CVBufferPropagateAttachments(source, output)
        context.render(
            image.transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)),
            to: output,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: CVImageBufferGetColorSpace(source)?.takeUnretainedValue() ?? CGColorSpace(name: CGColorSpace.sRGB)
        )
        return sampleBuffer(.init(pixelBuffer: output, timingSource: request.sampleBuffer))
    }

    private struct PixelBufferRequest {
        let width: Int
        let height: Int
        let format: OSType
    }

    private func pixelBuffer(_ request: PixelBufferRequest) -> CVPixelBuffer? {
        let size = CGSize(width: request.width, height: request.height)
        if pool == nil || poolSize != size || poolFormat != request.format {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: request.format,
                kCVPixelBufferWidthKey: request.width,
                kCVPixelBufferHeightKey: request.height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
            pool = created
            poolSize = size
            poolFormat = request.format
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    private struct SampleBufferRequest {
        let pixelBuffer: CVPixelBuffer
        let timingSource: CMSampleBuffer
    }

    private func sampleBuffer(_ request: SampleBufferRequest) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: request.pixelBuffer, formatDescriptionOut: &format
        ) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(request.timingSource, at: 0, timingInfoOut: &timing) == noErr else {
            return nil
        }
        var output: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: request.pixelBuffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &output
        ) == noErr else { return nil }
        return output
    }
}
