import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

struct CameraPopoutStyle: Equatable {
    let target: CGRect
    let cropAmount: CGPoint
    let cropPosition: CGPoint
    let fitsSource: Bool
    let cornerRadius: CGFloat
    let headroom: CGFloat

    struct PlacementRequest {
        let placement: SceneRenderLayerPlacement
        let headroom: CGFloat
    }

    init(_ request: PlacementRequest) {
        target = request.placement.targetRect
        cropAmount = request.placement.videoPlacement.sourceCropAmount
        cropPosition = request.placement.videoPlacement.sourceCropPosition
        fitsSource = request.placement.videoPlacement.contentMode == .aspectFit
        cornerRadius = request.placement.cornerRadius
        headroom = request.headroom
    }

    struct Request {
        let target: CGRect
        let cropAmount: CGPoint
        let cropPosition: CGPoint
        let fitsSource: Bool
        let cornerRadius: CGFloat
        let headroom: CGFloat
    }

    init(_ request: Request) {
        target = request.target
        cropAmount = request.cropAmount
        cropPosition = request.cropPosition
        fitsSource = request.fitsSource
        cornerRadius = request.cornerRadius
        headroom = request.headroom
    }

    var placement: VideoRenderPlacement {
        VideoRenderPlacement(kind: .camera, targetRect: target, sourceCropAmount: cropAmount,
                             sourceCropPosition: cropPosition, contentMode: fitsSource ? .aspectFit : .aspectFill)
    }

    static let defaultHeadroom: CGFloat = 0.2
    static let headroomRange: ClosedRange<CGFloat> = 0.1...0.45

    static func clampedHeadroom(_ headroom: CGFloat) -> CGFloat {
        min(headroomRange.upperBound, max(headroomRange.lowerBound, headroom))
    }

    func panel(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height * (1 - headroom))
    }
}

/// The last person mask Vision made, kept so a frame that looks the same can use it instead of running Vision again.
/// Renderers that work on the same video (the export's pool) share one.
final class CameraPopoutMaskCache: @unchecked Sendable {
    fileprivate struct Entry {
        let region: CGRect
        let thumbnail: [Float]
        let mask: CVPixelBuffer
    }

    struct MatchRequest {
        let region: CGRect
        let thumbnail: [Float]
    }

    /// Mean brightness change on a 64 × 48 picture of the visible camera. On a talking-head take, masks reused
    /// under it differed from a fresh one by 0.3 % on average, as much as two fresh masks of neighbouring frames.
    private static let maximumThumbnailDifference: Float = 0.006

    private let lock = NSLock()
    private var latest: Entry?

    fileprivate func mask(_ request: MatchRequest) -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard let latest, latest.region == request.region,
              latest.thumbnail.count == request.thumbnail.count, !request.thumbnail.isEmpty else { return nil }
        let difference = zip(latest.thumbnail, request.thumbnail).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
            / Float(request.thumbnail.count)
        return difference < Self.maximumThumbnailDifference ? latest.mask : nil
    }

    fileprivate func store(_ entry: Entry) {
        lock.lock()
        latest = entry
        lock.unlock()
    }
}

/// Cuts the person out of the camera picture so their head can rise above the panel.
/// Vision only sees the part of the camera that is on screen: at `.balanced` that is as sharp as `.accurate`
/// on the whole frame and several times faster. A frame that looks like the last one Vision saw reuses its mask,
/// refined against the new frame's own edges.
final class CameraPopoutRenderer: @unchecked Sendable {
    struct Request {
        let image: CIImage
        let style: CameraPopoutStyle
    }

    struct CompositeRequest {
        let image: CIImage
        let personMask: CIImage
        let style: CameraPopoutStyle
    }

    private struct MaskRequest {
        let image: CIImage
        let region: CGRect
    }

    /// The segmentation model works at 512 × 384, so a larger input only costs rendering time.
    private static let segmentationInputMaxDimension: CGFloat = 1_024
    private static let thumbnailSize = CGSize(width: 64, height: 48)
    /// Vision crashes when person segmentation requests run at the same time (a race in its detector lookup),
    /// and the Neural Engine runs them one after another anyway.
    private static let segmentationLock = NSLock()

    private let masks: CameraPopoutMaskCache
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(masks: CameraPopoutMaskCache) {
        self.masks = masks
    }

    func image(_ request: Request) -> CIImage {
        let source = request.image.extent
        guard source.width > 0, source.height > 0 else { return request.image }
        let region = request.style.placement.sourceCropRectangle(sourceExtent: source)
            .intersection(source).integral
        let mask = region.isNull || region.isEmpty ? nil : personMask(.init(image: request.image, region: region))
        return Self.composite(.init(
            image: request.image,
            personMask: mask ?? CIImage(color: .black).cropped(to: source),
            style: request.style
        ))
    }

    private func personMask(_ request: MaskRequest) -> CIImage? {
        let region = request.region
        let guide = request.image.cropped(to: region)
            .transformed(by: .init(translationX: -region.minX, y: -region.minY))
        guard let input = segmentationInput(guide) else { return nil }
        let match = CameraPopoutMaskCache.MatchRequest(region: region, thumbnail: thumbnail(input))
        guard let buffer = masks.mask(match) ?? segmentedMask(.init(input: input, match: match)) else { return nil }
        let upsample = CIFilter.edgePreserveUpsample()
        upsample.inputImage = guide
        upsample.smallImage = CIImage(cvPixelBuffer: buffer)
        upsample.spatialSigma = 3
        upsample.lumaSigma = 0.15
        return upsample.outputImage?
            .cropped(to: guide.extent)
            .transformed(by: .init(translationX: region.minX, y: region.minY))
    }

    private struct SegmentationRequest {
        let input: CVPixelBuffer
        let match: CameraPopoutMaskCache.MatchRequest
    }

    /// The picture Vision reads, drawn here rather than inside Vision so renderers draw in parallel and the lock
    /// only covers the model itself.
    private func segmentationInput(_ guide: CIImage) -> CVPixelBuffer? {
        let scale = min(1, Self.segmentationInputMaxDimension / max(guide.extent.width, guide.extent.height))
        let scaled = guide.transformed(by: .init(scaleX: scale, y: scale))
        let width = Int(scaled.extent.width.rounded(.down)), height = Int(scaled.extent.height.rounded(.down))
        guard width > 0, height > 0 else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        context.render(scaled, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buffer
    }

    /// Runs Vision, unless a frame that looks the same finished while this one waited its turn.
    private func segmentedMask(_ request: SegmentationRequest) -> CVPixelBuffer? {
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cvPixelBuffer: request.input, options: [:])
        Self.segmentationLock.lock()
        defer { Self.segmentationLock.unlock() }
        if let reused = masks.mask(request.match) { return reused }
        guard (try? handler.perform([segmentation])) != nil,
              let buffer = segmentation.results?.first?.pixelBuffer else { return nil }
        masks.store(.init(region: request.match.region, thumbnail: request.match.thumbnail, mask: buffer))
        return buffer
    }

    private func thumbnail(_ input: CVPixelBuffer) -> [Float] {
        let size = Self.thumbnailSize
        let picture = CIImage(cvPixelBuffer: input)
        let scaled = picture.transformed(by: .init(scaleX: size.width / picture.extent.width,
                                                   y: size.height / picture.extent.height))
        let width = Int(size.width), height = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        context.render(scaled, toBitmap: &bytes, rowBytes: width * 4,
                                bounds: CGRect(origin: scaled.extent.origin, size: size), format: .RGBA8, colorSpace: nil)
        return stride(from: 0, to: bytes.count, by: 4).map {
            (Float(bytes[$0]) + Float(bytes[$0 + 1]) + Float(bytes[$0 + 2])) / 765
        }
    }

    private static let panelSeamOverlap: CGFloat = 2

    static func composite(_ request: CompositeRequest) -> CIImage {
        let source = request.image.extent
        let style = request.style
        let sourceFrame = style.placement.sourceFrame(sourceAspectRatio: source.width / max(1, source.height))
        guard sourceFrame.width > 0, sourceFrame.height > 0, style.target.width > 0, style.target.height > 0 else {
            return request.image
        }
        let scale = source.width / sourceFrame.width
        let toSource = CGAffineTransform(translationX: -sourceFrame.minX, y: -sourceFrame.minY)
            .concatenating(.init(scaleX: scale, y: scale))
            .concatenating(.init(translationX: source.minX, y: source.minY))
        let panel = style.panel(in: style.target)
        let sourcePanel = panel.applying(toSource)
        let upper = CGRect(x: style.target.minX, y: panel.maxY, width: style.target.width,
                           height: style.target.maxY - panel.maxY).applying(toSource)
        // The head's mask reaches a little into the panel: where both stop on the same partly covered row,
        // the background showed through as a thin line across the hair.
        let headZone = CGRect(x: upper.minX, y: upper.minY - Self.panelSeamOverlap,
                              width: upper.width, height: upper.height + Self.panelSeamOverlap)
        let radius = min(style.cornerRadius * scale, min(sourcePanel.width, sourcePanel.height) / 2)
        let panelMask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: sourcePanel),
            "inputRadius": max(0, radius),
            "inputColor": CIColor.white
        ])?.outputImage ?? CIImage(color: .white).cropped(to: sourcePanel)
        let black = CIImage(color: .black).cropped(to: source)
        let mask = panelMask.cropped(to: sourcePanel).composited(over: black)
            .applyingFilter("CIMaximumCompositing", parameters: [
                kCIInputBackgroundImageKey: request.personMask.cropped(to: headZone).composited(over: black)
            ])
        return request.image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: source),
            kCIInputMaskImageKey: mask
        ]).cropped(to: source)
    }
}
