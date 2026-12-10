import BlitzRecorderDomain
import Foundation

public enum CaptureValueClamps: Sendable {
    public static func gain(_ gain: Double) -> Double {
        min(2.0, max(0.0, gain))
    }

    public static func canvasPadding(_ padding: Double) -> Double {
        min(0.16, max(0, padding))
    }

    public static func cameraCornerRadius(_ radius: Double) -> Double {
        min(0.25, max(0, radius))
    }

    public static func screenCornerRadius(_ radius: Double) -> Double {
        min(0.12, max(0, radius))
    }

    public static func normalizedRect(_ rect: DomainRect) -> DomainRect {
        let minX = min(rect.x, rect.x + rect.width)
        let maxXRaw = max(rect.x, rect.x + rect.width)
        let minY = min(rect.y, rect.y + rect.height)
        let maxYRaw = max(rect.y, rect.y + rect.height)
        let x = min(1, max(0, minX))
        let y = min(1, max(0, minY))
        let maxX = min(1, max(x, maxXRaw))
        let maxY = min(1, max(y, maxYRaw))
        return DomainRect(x: x, y: y, width: maxX - x, height: maxY - y)
    }

    public static func isEffectivelyFullDisplayCrop(_ rect: DomainRect) -> Bool {
        rect.minX <= 0.005
            && rect.minY <= 0.005
            && rect.width >= 0.99
            && rect.height >= 0.99
    }

    public static func persistedScreenCrop(_ crop: DomainRect) -> DomainRect? {
        let clamped = normalizedRect(crop)
        return isEffectivelyFullDisplayCrop(clamped) ? nil : clamped
    }
}

public struct AspectRatioStabilizer: Equatable, Sendable {
    public static let requiredFrames = 8
    public static let tolerance: Double = 0.002

    public private(set) var stable: Double?
    private var candidate: Double?
    private var candidateFrames = 0

    public init() {}

    public mutating func feed(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return stable ?? value }
        guard let current = stable else {
            stable = value
            return value
        }
        if abs(value - current) <= Self.tolerance {
            candidate = nil
            candidateFrames = 0
            return current
        }
        if let pending = candidate, abs(pending - value) <= Self.tolerance {
            candidateFrames += 1
        } else {
            candidate = value
            candidateFrames = 1
        }
        guard candidateFrames >= Self.requiredFrames else { return current }
        stable = value
        candidate = nil
        candidateFrames = 0
        return value
    }

    public mutating func reset() {
        stable = nil
        candidate = nil
        candidateFrames = 0
    }
}
