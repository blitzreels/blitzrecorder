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

/// How the person is cut out, for each place the cut is shown.
enum CameraPopoutDetail: Sendable {
    /// A smooth outline from Vision's `.balanced` model, about 10 ms a frame on an M4 Max: live cameras and playback.
    case live
    /// Follows curls and fingers with the `.accurate` model, about 30 ms a frame on an M4 Max: every frame of an
    /// export.
    case fine
    /// The `.fine` cut of one frame on its own: a frame the editor is stopped on has no neighbours to follow.
    case still

    fileprivate var quality: VNGeneratePersonSegmentationRequest.QualityLevel {
        switch self {
        case .live: .balanced
        case .fine, .still: .accurate
        }
    }

    /// The models work at 512 × 384 and 2016 × 1512, so a larger input only costs rendering time.
    fileprivate var inputMaxDimension: CGFloat {
        switch self {
        case .live: 1_024
        case .fine, .still: 2_016
        }
    }

    /// Mask values between which the cut goes from clear to solid. A band high in the mask keeps the edge a few
    /// pixels wide and leaves out what Vision is unsure of: the room around the hair, a lamp beside it.
    fileprivate var edge: ClosedRange<CGFloat> {
        switch self {
        case .live: 0.62...0.92
        case .fine, .still: 0.7...0.96
        }
    }

    /// Blur of the mask before it is firmed, in pixels of a 1080-line picture. Without it the outline is a pixel
    /// sharper and visibly restless from one frame to the next.
    fileprivate var softening: CGFloat {
        switch self {
        case .live: 1
        case .fine, .still: 1.5
        }
    }

    /// Share of this frame's mask and of the masks Vision made just before it, newest first. One Vision mask
    /// places the outline a pixel off, differently on every frame. On a talking-head take about 20 pixels of
    /// the outline flickered on each frame of a calm stretch and 170 while the person moved; with these shares
    /// none and 40, as steady as the soft cut this replaced.
    fileprivate var frameShares: [CGFloat] {
        switch self {
        case .live, .fine: [0.4, 0.3, 0.2, 0.1]
        case .still: [1]
        }
    }

    /// Mean brightness change on a 64 × 48 picture of the visible camera at which an earlier mask no longer
    /// counts: the person has moved too far for it, and the cut would trail them.
    fileprivate static let earlierMaskLimit: Float = 0.016

    /// Mean brightness change on a 64 × 48 picture of the visible camera under which the last mask is used again.
    /// On a talking-head take, masks reused under it were as close to a fresh one as two fresh masks of
    /// neighbouring frames. At 0.006 nine frames in ten reused a mask that trailed the head.
    fileprivate var maximumThumbnailDifference: Float {
        switch self {
        case .live: 0.001
        case .fine, .still: 0.0007
        }
    }
}

/// The person masks Vision made last, newest first. A frame that looks the same as the newest uses it instead of
/// running Vision again, and each frame's cut leans on the masks before it so the outline does not flicker.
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

    fileprivate struct SharedMask {
        let mask: CVPixelBuffer
        let share: CGFloat
    }

    fileprivate struct ShareRequest {
        let match: MatchRequest
        let mask: CVPixelBuffer
    }

    let detail: CameraPopoutDetail
    private let lock = NSLock()
    private var recent: [Entry] = []

    init(detail: CameraPopoutDetail) {
        self.detail = detail
    }

    fileprivate func mask(_ request: MatchRequest) -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard let latest = recent.first, let difference = Self.difference(.init(entry: latest, match: request)) else {
            return nil
        }
        return difference < detail.maximumThumbnailDifference ? latest.mask : nil
    }

    fileprivate func store(_ entry: Entry) {
        lock.lock()
        recent = [entry] + recent.filter { $0.region == entry.region }.prefix(detail.frameShares.count - 1)
        lock.unlock()
    }

    /// The frame's own mask and the earlier ones it leans on, with shares that add up to one. An earlier mask
    /// counts less the more the picture has changed since.
    fileprivate func shares(_ request: ShareRequest) -> [SharedMask] {
        lock.lock()
        defer { lock.unlock() }
        let weights = detail.frameShares
        var result = [SharedMask(mask: request.mask, share: weights[0])]
        for (weight, entry) in zip(weights.dropFirst(), recent.filter { $0.mask !== request.mask }) {
            guard let difference = Self.difference(.init(entry: entry, match: request.match)) else { continue }
            let closeness = CGFloat(max(0, 1 - difference / CameraPopoutDetail.earlierMaskLimit))
            if closeness > 0 { result.append(.init(mask: entry.mask, share: weight * closeness)) }
        }
        let total = result.reduce(CGFloat(0)) { $0 + $1.share }
        return result.map { .init(mask: $0.mask, share: $0.share / total) }
    }

    private struct DifferenceRequest {
        let entry: Entry
        let match: MatchRequest
    }

    private static func difference(_ request: DifferenceRequest) -> Float? {
        let earlier = request.entry.thumbnail, current = request.match.thumbnail
        guard request.entry.region == request.match.region, earlier.count == current.count, !current.isEmpty else {
            return nil
        }
        return zip(earlier, current).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(current.count)
    }
}

/// Cuts the person out of the camera picture so their head can rise above the panel.
/// Vision only sees the part of the camera that is on screen. Its mask is soft and reaches into the room, so the
/// cut is firmed to a few pixels and its outer pixels are repainted from the person's own colours: a soft
/// mask left a dark rim of the room on a light page. A frame that looks like the last one Vision saw reuses
/// its mask.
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

    private static let thumbnailSize = CGSize(width: 64, height: 48)
    /// Radii are tuned on a visible camera picture 1080 pixels high and follow its size from there.
    private static func unit(visibleHeight: CGFloat) -> CGFloat {
        max(0.5, visibleHeight / 1_080)
    }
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
        let small = Self.mixed(masks.shares(.init(match: match, mask: buffer)))
        guard let soft = softMask(.init(small: small, guide: guide)) else { return nil }
        return Self.firm(.init(mask: soft, edge: masks.detail.edge))
            .cropped(to: guide.extent)
            .transformed(by: .init(translationX: region.minX, y: region.minY))
    }

    /// Each mask carries its share as opacity, so adding them gives their weighted mean.
    private static func mixed(_ masks: [CameraPopoutMaskCache.SharedMask]) -> CIImage {
        let images = masks.map { shared in
            CIImage(cvPixelBuffer: shared.mask, options: [.colorSpace: NSNull()])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: shared.share)
                ])
        }
        return images.dropFirst().reduce(images[0]) { sum, image in
            image.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: sum])
        }
    }

    private struct SoftMaskRequest {
        let small: CIImage
        let guide: CIImage
    }

    /// Vision's mask at the size of the picture. The `.balanced` mask is coarser than the picture, so it is
    /// enlarged along the picture's own edges. The `.accurate` mask is finer than the picture and is resized as
    /// it is.
    private func softMask(_ request: SoftMaskRequest) -> CIImage? {
        let guide = request.guide
        let enlarged: CIImage?
        switch masks.detail {
        case .live:
            let upsample = CIFilter.edgePreserveUpsample()
            upsample.inputImage = guide
            upsample.smallImage = request.small
            upsample.spatialSigma = 3
            upsample.lumaSigma = 0.15
            enlarged = upsample.outputImage
        case .fine, .still:
            let small = request.small.extent
            guard small.width > 0, small.height > 0 else { return nil }
            enlarged = request.small.samplingLinear()
                .transformed(by: .init(scaleX: guide.extent.width / small.width,
                                       y: guide.extent.height / small.height))
        }
        return enlarged?.cropped(to: guide.extent)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: masks.detail.softening * Self.unit(visibleHeight: guide.extent.height))
            .cropped(to: guide.extent)
    }

    private struct FirmRequest {
        let mask: CIImage
        let edge: ClosedRange<CGFloat>
    }

    private static func firm(_ request: FirmRequest) -> CIImage {
        let gain = 1 / (request.edge.upperBound - request.edge.lowerBound)
        let offset = -request.edge.lowerBound * gain
        return request.mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            "inputBiasVector": CIVector(x: offset, y: offset, z: offset, w: 0)
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
    }

    private struct SegmentationRequest {
        let input: CVPixelBuffer
        let match: CameraPopoutMaskCache.MatchRequest
    }

    /// The picture Vision reads, drawn here rather than inside Vision so renderers draw in parallel and the lock
    /// only covers the model itself.
    private func segmentationInput(_ guide: CIImage) -> CVPixelBuffer? {
        let scale = min(1, masks.detail.inputMaxDimension / max(guide.extent.width, guide.extent.height))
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
        segmentation.qualityLevel = masks.detail.quality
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
        let base = sourcePanel.isEmpty ? black : panelMask.cropped(to: sourcePanel).composited(over: black)
        let mask = base.applyingFilter("CIMaximumCompositing", parameters: [
                kCIInputBackgroundImageKey: request.personMask.cropped(to: headZone).composited(over: black)
            ])
        let picture = edgeColours(.init(
            image: request.image,
            personMask: request.personMask,
            zone: upper,
            unit: unit(visibleHeight: style.target.height * scale)
        )).composited(over: request.image)
        return picture.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: source),
            kCIInputMaskImageKey: mask
        ]).cropped(to: source)
    }

    private struct EdgeColourRequest {
        let image: CIImage
        let personMask: CIImage
        let zone: CGRect
        let unit: CGFloat
    }

    /// The outermost pixels of the person are mixed with the room behind them. Above the panel they are repainted
    /// with the person's colours from a few pixels further in, so no rim of the room sits on the page behind.
    /// A faint copy of the picture keeps the average defined where the person is far away.
    private static func edgeColours(_ request: EdgeColourRequest) -> CIImage {
        let source = request.image.extent
        let zone = request.zone.intersection(source)
        guard !zone.isNull, !zone.isEmpty else { return CIImage.empty() }
        let inset = 3 * request.unit
        let reach = 5 * request.unit
        let working = zone.insetBy(dx: -(inset + 4 * reach), dy: -(inset + 4 * reach)).intersection(source)
        let core = request.personMask.cropped(to: working)
            .composited(over: CIImage(color: .black).cropped(to: working))
            .applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: inset])
            .cropped(to: working)
        let picture = request.image.cropped(to: working)
        let inside = picture.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: working),
            kCIInputMaskImageKey: core
        ])
        let faint = picture.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.02)
        ])
        let spread = inside.composited(over: faint)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: reach)
            .cropped(to: zone)
            .unpremultiplyingAlpha()
            .settingAlphaOne(in: zone)
        return picture.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: spread,
            kCIInputMaskImageKey: core
        ]).cropped(to: zone)
    }
}
