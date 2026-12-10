import Foundation

/// Platform-agnostic 2D point replacing `CGPoint` inside portable domain and engine modules.
public struct DomainPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = DomainPoint(x: 0, y: 0)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func clamped(min minValue: Double, max maxValue: Double) -> DomainPoint {
        DomainPoint(
            x: Swift.min(maxValue, Swift.max(minValue, x)),
            y: Swift.min(maxValue, Swift.max(minValue, y))
        )
    }

    public func interpolated(to other: DomainPoint, progress: Double) -> DomainPoint {
        let t = Swift.min(1, Swift.max(0, progress))
        return DomainPoint(
            x: x + (other.x - x) * t,
            y: y + (other.y - y) * t
        )
    }
}

/// Platform-agnostic 2D size replacing `CGSize` inside portable domain and engine modules.
public struct DomainSize: Codable, Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public static let zero = DomainSize(width: 0, height: 0)

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public var aspectRatio: Double {
        guard height > 0 else { return 0 }
        return width / height
    }

    public var isEmpty: Bool {
        width <= 0 || height <= 0
    }
}

/// Coordinate origin convention used by a renderer or UI viewport.
public enum DomainCanvasOrigin: String, Codable, Equatable, Sendable {
    /// Origin (0, 0) at top-left (Web/Canvas, Win32/D3D, Vulkan/wgpu, SwiftUI).
    case upperLeft
    /// Origin (0, 0) at bottom-left (CoreImage, Metal texture math on macOS).
    case lowerLeft
}

/// Platform-agnostic rectangle replacing `CGRect` inside portable domain and engine modules.
public struct DomainRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let zero = DomainRect(x: 0, y: 0, width: 0, height: 0)
    public static let unit = DomainRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(origin: DomainPoint, size: DomainSize) {
        self.x = origin.x
        self.y = origin.y
        self.width = size.width
        self.height = size.height
    }

    public init(_ normalized: NormalizedRect) {
        self.x = normalized.x
        self.y = normalized.y
        self.width = normalized.width
        self.height = normalized.height
    }

    public var normalizedRect: NormalizedRect {
        NormalizedRect(x: x, y: y, width: width, height: height)
    }

    public var origin: DomainPoint { DomainPoint(x: x, y: y) }
    public var size: DomainSize { DomainSize(width: width, height: height) }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
    public var aspectRatio: Double { size.aspectRatio }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public var isAlmostFullCanvas: Bool {
        abs(x) <= 0.0001 && abs(y) <= 0.0001 && abs(width - 1) <= 0.0001 && abs(height - 1) <= 0.0001
    }

    public func insetBy(dx: Double, dy: Double) -> DomainRect {
        let newWidth = Swift.max(0, width - dx * 2)
        let newHeight = Swift.max(0, height - dy * 2)
        return DomainRect(
            x: x + dx,
            y: y + dy,
            width: newWidth,
            height: newHeight
        )
    }

    /// Converts a normalized rectangle (0...1 in upper-left space) into canvas pixels for the requested origin.
    public func resolved(in canvas: DomainSize, origin: DomainCanvasOrigin = .upperLeft) -> DomainRect {
        let px = x * canvas.width
        let pw = width * canvas.width
        let ph = height * canvas.height
        let py: Double
        switch origin {
        case .upperLeft:
            py = y * canvas.height
        case .lowerLeft:
            py = canvas.height - (y + height) * canvas.height
        }
        return DomainRect(x: px, y: py, width: pw, height: ph)
    }

    /// Computes normalized source UV rect `[0...1]` for aspect-fill or aspect-fit cropping.
    public static func sourceUVRect(
        sourceAspectRatio: Double,
        targetAspectRatio: Double,
        fill: Bool,
        cropAmount: DomainPoint = .zero,
        cropPosition: DomainPoint = .zero
    ) -> DomainRect {
        guard sourceAspectRatio > 0, targetAspectRatio > 0 else {
            return .unit
        }

        let amountX = Swift.min(0.85, Swift.max(0, cropAmount.x))
        let amountY = Swift.min(0.85, Swift.max(0, cropAmount.y))
        let posX = Swift.min(1, Swift.max(-1, cropPosition.x))
        let posY = Swift.min(1, Swift.max(-1, cropPosition.y))

        var uvWidth = 1.0
        var uvHeight = 1.0

        if fill {
            if sourceAspectRatio > targetAspectRatio {
                uvWidth = targetAspectRatio / sourceAspectRatio
            } else if sourceAspectRatio < targetAspectRatio {
                uvHeight = sourceAspectRatio / targetAspectRatio
            }
        }

        uvWidth *= (1.0 - amountX)
        uvHeight *= (1.0 - amountY)

        let slackX = Swift.max(0, 1.0 - uvWidth)
        let slackY = Swift.max(0, 1.0 - uvHeight)
        let u = slackX * 0.5 * (1.0 + posX)
        let v = slackY * 0.5 * (1.0 + posY)

        return DomainRect(x: u, y: v, width: uvWidth, height: uvHeight)
    }

    /// Computes an aspect-fit target rect inside `self` for a source with `sourceAspectRatio`.
    public func aspectFitted(sourceAspectRatio: Double) -> DomainRect {
        guard sourceAspectRatio > 0, !isEmpty else { return self }
        let targetAspect = aspectRatio
        if sourceAspectRatio > targetAspect {
            let fittedHeight = width / sourceAspectRatio
            return DomainRect(x: x, y: y + (height - fittedHeight) * 0.5, width: width, height: fittedHeight)
        } else {
            let fittedWidth = height * sourceAspectRatio
            return DomainRect(x: x + (width - fittedWidth) * 0.5, y: y, width: fittedWidth, height: height)
        }
    }

    public func interpolated(to other: DomainRect, progress: Double) -> DomainRect {
        let t = Swift.min(1, Swift.max(0, progress))
        return DomainRect(
            x: x + (other.x - x) * t,
            y: y + (other.y - y) * t,
            width: width + (other.width - width) * t,
            height: height + (other.height - height) * t
        )
    }
}
