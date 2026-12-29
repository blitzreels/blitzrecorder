import AppKit
import AVFoundation
import CoreImage
import ImageIO
import SwiftUI

/// A single soft radial color blob, the building block of the mesh-style canvas
/// backgrounds. Coordinates are normalized in a **top-left** origin space; the
/// radius is normalized to the canvas's long edge so blobs scale on any aspect.
struct CanvasBackgroundBlob {
    var center: CGPoint
    var radius: CGFloat
    var color: NSColor
    var alpha: CGFloat
}

/// Declarative recipe for a canvas background: a vertical base gradient with a
/// handful of overlapping radial blobs (the "mesh gradient" technique used by
/// Screen Studio / macOS wallpapers) plus a faint grain to kill 8-bit banding.
struct CanvasBackgroundDescriptor {
    /// Top → bottom base gradient stops `(color, location 0...1)`.
    var baseStops: [(color: NSColor, location: CGFloat)]
    var blobs: [CanvasBackgroundBlob]
    /// `true` → blobs blend additively (`.plusLighter`) for a luminous glow on
    /// dark bases. `false` → normal blending, used by light styles (Silver).
    var glow: Bool
    /// Drawn alpha of the tiled grain (0 = none). Subtle dither, ~0.04–0.06.
    var grain: CGFloat
    /// A representative flat color (export fallback / solid instruction bg).
    var representative: NSColor
}

struct CanvasAppearance {
    let style: CanvasBackgroundStyle

    var descriptor: CanvasBackgroundDescriptor { style.descriptor }

    var solidCGColor: CGColor { descriptor.representative.cgColor }

    /// Seconds for one full loop of the animated drift. Slow on purpose — the
    /// motion should read as ambient, not busy.
    static let animationLoopDuration: Double = 8.0

    /// Where a blob sits at a given loop `phase` (0...1). Each blob orbits a small
    /// ellipse an integer number of times per loop, so the motion is seamless
    /// (phase 0 == phase 1) and every blob drifts on its own axis/phase.
    static func animatedCenter(_ base: CGPoint, index: Int, phase: Double) -> CGPoint {
        let cycles: Double = (index % 2 == 0) ? 1 : 2
        let direction: Double = (index % 2 == 0) ? 1 : -1
        let amplitudeX = 0.05
        let amplitudeY = 0.055
        let angle = 2 * Double.pi * cycles * phase * direction + Double(index) * 1.7
        return CGPoint(
            x: base.x + CGFloat(amplitudeX * cos(angle)),
            y: base.y + CGFloat(amplitudeY * sin(angle))
        )
    }

    /// Render the background to a CGImage in a top-left origin space. Pure and
    /// thread-safe (Core Graphics only), so it feeds the live preview, the
    /// recording compositor, the export merger, and the SwiftUI swatches alike.
    /// `animationPhase` nil = static (authored blob positions); non-nil applies
    /// the drift for that loop phase.
    func renderCGImage(pixelWidth: Int, pixelHeight: Int, animationPhase: Double? = nil) -> CGImage? {
        let w = max(1, pixelWidth)
        let h = max(1, pixelHeight)

        if let url = style.loopVideoURL {
            return CanvasVideoLoop().picture(.init(url: url, phase: animationPhase ?? 0,
                                                   canvas: CGRect(x: 0, y: 0, width: w, height: h)))
        }
        if let wallpaper = style.systemWallpaperImage(pixelWidth: w, pixelHeight: h) {
            return wallpaper
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Flip into a top-left origin space so blob coordinates read naturally
        // and match SwiftUI / CALayer geometry.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let size = CGSize(width: w, height: h)
        let longEdge = max(size.width, size.height)
        let descriptor = self.descriptor

        // Base gradient (vertical).
        if let palette = style.foldPalette {
            Self.drawFolds(.init(context: ctx, size: size, palette: palette))
        } else if descriptor.baseStops.count <= 1 {
            ctx.setFillColor((descriptor.baseStops.first?.color ?? .black).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
        } else {
            let colors = descriptor.baseStops.map { $0.color.cgColor } as CFArray
            let locations = descriptor.baseStops.map { $0.location }
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: size.width / 2, y: 0),
                    end: CGPoint(x: size.width / 2, y: size.height),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        }

        // Soft radial blobs.
        if !descriptor.blobs.isEmpty {
            ctx.saveGState()
            ctx.setBlendMode(descriptor.glow ? .plusLighter : .normal)
            for (index, blob) in descriptor.blobs.enumerated() {
                let peak = blob.color.withAlphaComponent(blob.alpha).cgColor
                let mid = blob.color.withAlphaComponent(blob.alpha * 0.4).cgColor
                let clear = blob.color.withAlphaComponent(0).cgColor
                guard let gradient = CGGradient(
                    colorsSpace: colorSpace,
                    colors: [peak, mid, clear] as CFArray,
                    locations: [0, 0.5, 1]
                ) else { continue }
                let normalizedCenter = animationPhase.map {
                    Self.animatedCenter(blob.center, index: index, phase: $0)
                } ?? blob.center
                let center = CGPoint(x: normalizedCenter.x * size.width, y: normalizedCenter.y * size.height)
                ctx.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: blob.radius * longEdge,
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // Faint grain to break banding on smooth dark gradients.
        if descriptor.grain > 0, let tile = Self.grainTile {
            ctx.saveGState()
            ctx.setBlendMode(.plusLighter)
            ctx.setAlpha(descriptor.grain)
            let tileSize: CGFloat = 128
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    ctx.draw(tile, in: CGRect(x: x, y: y, width: tileSize, height: tileSize))
                    x += tileSize
                }
                y += tileSize
            }
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// CIImage for the recording compositor. Upright and positioned at `rect`.
    func ciImage(in rect: CGRect) -> CIImage {
        let width = max(1, Int(rect.width.rounded(.up)))
        let height = max(1, Int(rect.height.rounded(.up)))
        guard rect.width > 0, rect.height > 0,
              let cgImage = renderCGImage(pixelWidth: width, pixelHeight: height) else {
            return CIImage(color: CIColor(cgColor: solidCGColor)).cropped(to: rect)
        }
        return CIImage(cgImage: cgImage)
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: rect)
    }

    /// 128×128 white-noise tile, generated once and shared read-only across the
    /// preview (main) and compositor (render queue) threads.
    private static let grainTile: CGImage? = {
        let n = 128
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let v = UInt8.random(in: 0...255)
            bytes[i * 4 + 0] = v
            bytes[i * 4 + 1] = v
            bytes[i * 4 + 2] = v
            bytes[i * 4 + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return bytes.withUnsafeMutableBytes { ptr -> CGImage? in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: n,
                height: n,
                bitsPerComponent: 8,
                bytesPerRow: n * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }()
}

extension CanvasBackgroundStyle {
    var appearance: CanvasAppearance { CanvasAppearance(style: self) }

    var loopVideoURL: URL? {
        guard let url = customImageURL, url.pathExtension.lowercased() == "mp4" else { return nil }
        return url
    }

    var supportsBackgroundAnimation: Bool {
        loopVideoURL != nil || (!isImageBased && base != .black && solidColor == nil && !Self.folds.contains(base))
    }

    var isImageBased: Bool { isSystemWallpaper || customImageURL != nil }

    var isSystemWallpaper: Bool { !systemWallpaperCandidates.isEmpty }


    static let pickerWallpapers: [CanvasBackgroundStyle] = {
        let installed = allCases.filter { style in
            style != .macOSSonomaHorizon
                && style.systemWallpaperCandidates.contains { FileManager.default.fileExists(atPath: $0) }
        }
        return Array(installed.prefix(installed.count < 4 ? installed.count : installed.count / 4 * 4))
    }()

    var isSeasonalWallpaper: Bool {
        switch base {
        case .seasonalSpringAurora,
             .seasonalSummerCoast,
             .seasonalAutumnSonoma,
             .seasonalWinterFrost,
             .seasonalMidnightLake:
            return true
        default:
            return false
        }
    }

    var isStudioWallpaper: Bool {
        switch base {
        case .studioGraphiteGlass,
             .studioPaperWhite,
             .studioSoftSpotlight:
            return true
        default:
            return false
        }
    }

    fileprivate var systemWallpaperCandidates: [String] {
        switch base {
        case .macOSSonoma:
            return [
                "/System/Library/Desktop Pictures/Sonoma.heic",
                "/System/Library/Desktop Pictures/.thumbnails/Sonoma.heic"
            ]
        case .macOSSonomaHorizon:
            return [
                "/System/Library/Desktop Pictures/.wallpapers/Sonoma Horizon/Sonoma Horizon.heic",
                "/System/Library/Desktop Pictures/.wallpapers/Sonoma Horizon/Sonoma Horizon Thumbnail@2x.png"
            ]
        case .macOSRadialSky:
            return [
                "/System/Library/Desktop Pictures/Radial Sky Blue.heic"
            ]
        case .macOSIMacBlue:
            return [
                "/System/Library/Desktop Pictures/iMac Blue.heic"
            ]
        case .macOSIMacPurple:
            return [
                "/System/Library/Desktop Pictures/iMac Purple.heic"
            ]
        case .macOSVentura:
            return [
                "/System/Library/Desktop Pictures/Ventura Graphic.heic"
            ]
        case .macOSMonterey:
            return [
                "/System/Library/Desktop Pictures/Monterey Graphic.heic"
            ]
        case .macOSBigSur:
            return [
                "/System/Library/Desktop Pictures/Big Sur.heic"
            ]
        default:
            return []
        }
    }

    fileprivate func systemWallpaperImage(pixelWidth: Int, pixelHeight: Int) -> CGImage? {
        let candidates = customImageURL.map { [$0.path] } ?? systemWallpaperCandidates
        guard !candidates.isEmpty, let source = SystemWallpaperImageCache.sourceImage(
            for: candidates,
            minimumLongEdge: min(pixelWidth, pixelHeight)
        ) else {
            return nil
        }
        return SystemWallpaperImageCache.aspectFill(
            source,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            representative: descriptor.representative.cgColor,
            blurFraction: blur.radiusFraction
        )
    }
}

/// Main-thread cache of rendered background images for SwiftUI swatches and
/// scene thumbnails, rendered at the shape they are shown in so artwork is never cropped.
@MainActor
enum CanvasBackgroundSwatchCache {
    struct Swatch: Hashable {
        let style: CanvasBackgroundStyle
        let aspectRatio: CGFloat
    }

    private static let longSide: CGFloat = 320
    private static var cache: [Swatch: Image] = [:]

    static func image(_ style: CanvasBackgroundStyle) -> Image {
        image(Swatch(style: style, aspectRatio: 1))
    }

    static func image(_ swatch: Swatch) -> Image {
        if let cached = cache[swatch] { return cached }
        let width = Int((longSide * min(1, swatch.aspectRatio)).rounded())
        let height = Int((longSide / max(1, swatch.aspectRatio)).rounded())
        let image: Image
        if let cgImage = swatch.style.appearance.renderCGImage(pixelWidth: width, pixelHeight: height) {
            image = Image(decorative: cgImage, scale: 1, orientation: .up)
        } else {
            image = Image(systemName: "square.fill")
        }
        cache[swatch] = image
        return image
    }
}

final class CanvasVideoLoop: @unchecked Sendable {
    static let framesPerSecond = 30
    static let frameCount = Int(CanvasAppearance.animationLoopDuration) * framesPerSecond
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var source: URL?
    private var lastIndex = -1
    private var lastImage: CIImage?

    struct Request {
        let url: URL
        let phase: Double
        let canvas: CGRect
    }

    static func canImport(_ url: URL) -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first,
              track.preferredTransform.isIdentity,
              abs(track.nominalFrameRate - Float(framesPerSecond)) < 0.01,
              abs(track.timeRange.duration.seconds - CanvasAppearance.animationLoopDuration) < 0.001,
              track.naturalSize.width > 0, track.naturalSize.height > 0,
              max(track.naturalSize.width, track.naturalSize.height) <= 4096 else { return false }
        let loop = CanvasVideoLoop()
        let rect = CGRect(origin: .zero, size: track.naturalSize)
        return loop.image(.init(url: url, phase: 0, canvas: rect)) != nil
            && loop.image(.init(url: url, phase: 1 - 1 / Double(frameCount), canvas: rect)) != nil
    }

    func picture(_ request: Request) -> CGImage? {
        guard let image = image(request) else { return nil }
        return Self.context.createCGImage(image, from: request.canvas)
    }

    func image(_ request: Request) -> CIImage? {
        guard request.phase.isFinite, !request.canvas.isEmpty else { return nil }
        let phase = request.phase - floor(request.phase)
        let index = min(Self.frameCount - 1, Int(phase * Double(Self.frameCount) + 0.000001))
        return lock.withLock {
            if source != request.url || index < lastIndex || index - lastIndex > 12 || output == nil {
                reader?.cancelReading()
                output = nil
                lastImage = nil
                let asset = AVURLAsset(url: request.url)
                guard let track = asset.tracks(withMediaType: .video).first,
                      let next = try? AVAssetReader(asset: asset) else { return nil }
                let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
                video.alwaysCopiesSampleData = false
                guard next.canAdd(video) else { return nil }
                next.add(video)
                let offset = CMTime(value: Int64(index), timescale: CMTimeScale(Self.framesPerSecond))
                next.timeRange = CMTimeRange(start: track.timeRange.start + offset, duration: .positiveInfinity)
                guard next.startReading() else { return nil }
                reader = next
                output = video
                source = request.url
                lastIndex = index - 1
            }
            while lastIndex < index {
                guard let sample = output?.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else {
                    output = nil
                    return nil
                }
                lastIndex += 1
                lastImage = CIImage(cvPixelBuffer: buffer)
            }
            guard let image = lastImage else { return nil }
            let target = request.canvas
            let scale = max(target.width / image.extent.width, target.height / image.extent.height)
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                              tx: target.midX - image.extent.midX * scale,
                                              ty: target.midY - image.extent.midY * scale)
            return image.transformed(by: transform).cropped(to: target)
        }
    }
}
