import AppKit

enum CanvasLook: String, CaseIterable {
    case full = "Full"
    case tide = "Tide"
    case bloom = "Bloom"
    case linen = "Linen"

    var background: CanvasBackgroundStyle {
        switch self {
        case .full: .black
        case .tide: .tide
        case .bloom: .bloom
        case .linen: .linen
        }
    }

    var padding: CGFloat {
        switch self {
        case .full: 0
        case .tide: 0.04
        case .bloom: 0.065
        case .linen: 0.09
        }
    }

    var radius: CGFloat {
        switch self {
        case .full: 0
        case .tide: 0.02
        case .bloom: 0.04
        case .linen: 0.025
        }
    }

    var shadow: Bool { self != .full }

    func matches(_ scene: RecordingScene) -> Bool {
        scene.canvasBackgroundStyle == background && scene.canvasPadding == padding
            && scene.screenCornerRadius == radius && scene.screenShadowEnabled == shadow
    }

    func apply(to scene: inout RecordingScene) {
        scene.canvasBackgroundStyle = background
        scene.canvasPadding = padding
        scene.screenCornerRadius = radius
        scene.screenShadowEnabled = shadow
        scene.canvasBackgroundAnimated = false
    }
}

extension CanvasBackgroundStyle {
    static let folds: [Self] = [.tide, .bloom, .linen, .iris]

    var foldPalette: [NSColor]? {
        let colors: [UInt32]
        switch base {
        case .tide: colors = [0x052337, 0x12668A, 0x8BF8D8, 0x218B96, 0x07172F, 0x405BE4]
        case .bloom: colors = [0x581B5B, 0xED567D, 0xFFE2AC, 0xFF9163, 0xA22463, 0x5734A4]
        case .linen: colors = [0xB5A893, 0xF5EFE1, 0xFFFFF9, 0xDED5C6, 0xAC9D90, 0xFFFAED]
        case .iris: colors = [0x170E44, 0x5360DA, 0xEFE2FF, 0xB390FF, 0x312278, 0xE061AB]
        default: return nil
        }
        return colors.map {
            NSColor(srgbRed: CGFloat($0 >> 16) / 255, green: CGFloat(($0 >> 8) & 255) / 255,
                    blue: CGFloat($0 & 255) / 255, alpha: 1)
        }
    }
}

extension CanvasAppearance {
    struct FoldRequest {
        let context: CGContext
        let size: CGSize
        let palette: [NSColor]
    }

    static func drawFolds(_ request: FoldRequest) {
        let context = request.context
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: request.size.width, y: request.size.height)
        let palette = request.palette
        struct Sweep {
            let start: CGPoint
            let end: CGPoint
            let colors: [Int]
        }
        func shade(_ sweep: Sweep) {
            let colors = sweep.colors.map { palette[$0].cgColor }
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                            colors: colors as CFArray, locations: nil) else { return }
            context.drawLinearGradient(gradient, start: sweep.start, end: sweep.end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        shade(.init(start: .zero, end: CGPoint(x: 0.6, y: 1), colors: [4, 1, 3, 2]))
        context.beginPath()
        context.move(to: CGPoint(x: -0.1, y: 0.68))
        context.addCurve(to: CGPoint(x: 0.86, y: -0.1), control1: CGPoint(x: 0.38, y: 0.57),
                         control2: CGPoint(x: 0.13, y: 0.04))
        context.addLine(to: CGPoint(x: 1.1, y: -0.1))
        context.addLine(to: CGPoint(x: 1.1, y: 1.1))
        context.addLine(to: CGPoint(x: -0.1, y: 1.1))
        context.clip()
        shade(.init(start: CGPoint(x: 0.25, y: 0.18), end: CGPoint(x: 0.85, y: 0.9), colors: [2, 3, 1, 0, 5]))
        context.move(to: CGPoint(x: -0.1, y: 0.77))
        context.addCurve(to: CGPoint(x: 1.1, y: -0.06), control1: CGPoint(x: 0.66, y: 0.94),
                         control2: CGPoint(x: 0.47, y: -0.03))
        context.addLine(to: CGPoint(x: 1.1, y: 1.1))
        context.addLine(to: CGPoint(x: -0.1, y: 1.1))
        context.clip()
        shade(.init(start: CGPoint(x: 0.1, y: 0.9), end: CGPoint(x: 1, y: 0.15), colors: [0, 1, 5, 3, 2]))
        context.move(to: CGPoint(x: 0.12, y: 1.1))
        context.addCurve(to: CGPoint(x: 1.1, y: 0.28), control1: CGPoint(x: 0.55, y: 0.76),
                         control2: CGPoint(x: 1.02, y: 1.02))
        context.addLine(to: CGPoint(x: 1.1, y: 1.1))
        context.clip()
        shade(.init(start: CGPoint(x: 0.56, y: 0.7), end: CGPoint(x: 0.95, y: 1.04), colors: [2, 3, 1, 4]))
    }
}
