import CoreGraphics
import Foundation

struct LaunchOverlay: Codable, Equatable {
    var visible = false
    var showsQR = true
    var scale = 1.0
    var center: CGPoint?

    static let sizeRange = 0.55...1.20

    func frame(in canvas: CGSize) -> CGRect {
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        let naturalWidth: CGFloat = showsQR ? 860 : 650
        let ratio = min(canvas.width, canvas.height) / 1080
        let factor = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, scale))
        let width = min(canvas.width, (naturalWidth * ratio * factor).rounded())
        let height = min(canvas.height, (254 * ratio * factor).rounded())
        let portrait = canvas.height > canvas.width
        let position = center ?? (portrait ? CGPoint(x: 0.46, y: 0.32) : CGPoint(x: 0.25, y: 0.18))
        let x = min(canvas.width - width, max(0, (position.x * canvas.width - width / 2).rounded()))
        let y = min(canvas.height - height, max(0, (position.y * canvas.height - height / 2).rounded()))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    struct Drag {
        let start: CGRect
        let delta: CGSize
        let canvas: CGSize
    }

    func moved(_ drag: Drag) -> Self {
        guard drag.canvas.width > 0, drag.canvas.height > 0 else { return self }
        var result = self
        result.center = CGPoint(x: (drag.start.midX + drag.delta.width) / drag.canvas.width,
                                y: (drag.start.midY + drag.delta.height) / drag.canvas.height)
        let clamped = result.frame(in: drag.canvas)
        result.center = CGPoint(x: clamped.midX / drag.canvas.width, y: clamped.midY / drag.canvas.height)
        return result
    }
}
