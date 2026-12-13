import CoreImage
import QuartzCore

enum ChromeToolbarRendering {
    struct Patch {
        let image: CIImage
        let rect: CGRect
        let part: ChromePrivacy.Part
    }

    struct Preview {
        let layer: CALayer
        let part: ChromePrivacy.Part
    }

    private struct Shape {
        let size: CGSize
        let part: ChromePrivacy.Part

        var radius: CGFloat { min(size.width / 2, size.height * (part == .address ? 0.5 : 0.18)) }
        var blur: CGFloat { max(4, size.height * (part == .tabs ? 0.28 : 0.34)) }
    }

    static func patch(_ request: Patch) -> CIImage {
        let rect = request.rect
        let shape = Shape(size: rect.size, part: request.part)
        let inset = floor(rect.height * 0.12)
        let source = request.image.clampedToExtent().cropped(to: rect.insetBy(dx: 0, dy: inset)).clampedToExtent()
        var frost = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: shape.blur])
            .cropped(to: rect)
        if let glass = artwork(shape) {
            let overlay = CIImage(cgImage: glass).transformed(by: .init(translationX: rect.minX, y: rect.minY))
            frost = overlay.composited(over: frost)
        }
        return frost.rounded(to: rect, radius: shape.radius)
    }

    @MainActor
    static func configure(_ preview: Preview) {
        let layer = preview.layer
        let shape = Shape(size: layer.bounds.size, part: preview.part)
        let blur = CIFilter(name: "CIGaussianBlur")
        blur?.setValue(shape.blur, forKey: kCIInputRadiusKey)
        layer.backgroundFilters = blur.map { [$0] }
        layer.cornerRadius = shape.radius
        layer.contents = artwork(.init(size: CGSize(width: ceil(shape.size.width * 2),
                                                     height: ceil(shape.size.height * 2)), part: preview.part))
    }

    private nonisolated(unsafe) static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    private static func artwork(_ shape: Shape) -> CGImage? {
        let size = shape.size
        guard size.width > 0, size.height > 0 else { return nil }
        let key = "\(shape.part.rawValue)-\(size.width)-\(size.height)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(origin: .zero, size: size)
        let h = size.height
        let address = shape.part == .address
        context.setFillColor(red: 0.055, green: 0.08, blue: 0.13, alpha: address ? 0.38 : 0.08)
        context.fill(bounds)
        if shape.part == .tabs {
            let count = max(1, Int((size.width / (h * 4.5)).rounded()))
            context.setLineCap(.round)
            context.setLineWidth(max(1, h * 0.03))
            context.setStrokeColor(gray: 1, alpha: 0.18)
            for column in 1..<count {
                let x = floor(CGFloat(column) * size.width / CGFloat(count)) + 0.5
                context.move(to: CGPoint(x: x, y: h * 0.28))
                context.addLine(to: CGPoint(x: x, y: h * 0.72))
            }
            context.strokePath()
        }
        if address, size.width > h * 4 {
            let line = max(1, h * 0.026)
            context.setLineWidth(line)
            context.setStrokeColor(gray: 1, alpha: 0.17)
            context.addPath(CGPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2),
                                   cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
            context.strokePath()
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.scaleBy(x: h / 32, y: h / 32)
            context.setFillColor(gray: 1, alpha: 0.9)
            context.setStrokeColor(gray: 1, alpha: 0.9)
            context.setLineWidth(1.7)
            context.addArc(center: CGPoint(x: -23, y: 3), radius: 3.4, startAngle: 0, endAngle: .pi, clockwise: false)
            context.strokePath()
            context.fill(CGRect(x: -27.25, y: 1, width: 1.7, height: 2))
            context.fill(CGRect(x: -20.45, y: 1, width: 1.7, height: 2))
            context.addPath(CGPath(roundedRect: CGRect(x: -28.5, y: -6, width: 11, height: 8),
                                   cornerWidth: 2, cornerHeight: 2, transform: nil))
            context.fillPath()
            context.setFillColor(gray: 1, alpha: 0.67)
            for x in stride(from: -8, through: 28, by: 9) {
                context.fillEllipse(in: CGRect(x: x - 2, y: -2, width: 4, height: 4))
            }
        }
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
