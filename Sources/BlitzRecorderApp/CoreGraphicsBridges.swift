import CoreGraphics
import Foundation

extension DomainRect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

extension CaptureValueClamps {
    static func canvasPadding(_ padding: CGFloat) -> CGFloat {
        CGFloat(canvasPadding(Double(padding)))
    }

    static func cameraCornerRadius(_ radius: CGFloat) -> CGFloat {
        CGFloat(cameraCornerRadius(Double(radius)))
    }

    static func screenCornerRadius(_ radius: CGFloat) -> CGFloat {
        CGFloat(screenCornerRadius(Double(radius)))
    }

    static func normalizedRect(_ rect: CGRect) -> CGRect {
        normalizedRect(DomainRect(rect.standardized)).cgRect
    }

    static func isEffectivelyFullDisplayCrop(_ rect: CGRect) -> Bool {
        isEffectivelyFullDisplayCrop(DomainRect(rect))
    }

    static func persistedScreenCrop(_ crop: CGRect) -> CGRect? {
        persistedScreenCrop(DomainRect(crop.standardized))?.cgRect
    }
}

extension AspectRatioStabilizer {
    mutating func feed(_ value: CGFloat) -> CGFloat {
        CGFloat(feed(Double(value)))
    }
}

extension CaptionTrack {
    var frame: CGRect? {
        get { portableFrame?.cgRect }
        set { portableFrame = newValue.map(DomainRect.init) }
    }
}
