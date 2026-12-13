import AppKit

func writeMotion(style: CanvasBackgroundStyle, code: Int, aspect: Int, folder: URL) throws {
    let (width, height) = [(128, 72), (72, 128), (96, 96)][aspect]
    let columns = 12, rows = 8
    guard let context = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    for frame in 0..<(columns * rows) {
        try autoreleasepool {
            let phase = Double(frame) / Double(columns * rows)
            guard let image = CanvasAppearance(style: style).renderCGImage(pixelWidth: width, pixelHeight: height,
                                                                          animationPhase: phase) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let x = width * (frame % columns)
            let y = height * (rows - 1 - frame / columns)
            context.draw(image, in: CGRect(x: x, y: y, width: width, height: height))
        }
    }
    let file = folder.appendingPathComponent("\(code + 100)-\(aspect).jpg")
    guard let sheet = context.makeImage(),
          let output = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(output, sheet, [kCGImageDestinationLossyCompressionQuality: 0.90,
                                               kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

let dimensions = [(768, 432), (432, 768), (576, 576)]
let folder = URL(fileURLWithPath: "Apps/Desktop/ui/gradients", isDirectory: true)
print("enum BackgroundCatalog {")
print("    static let presets = [")
let folds = ["tide", "bloom", "linen", "iris"]
let presets = CanvasBackgroundStyle.allCases.filter { !folds.contains($0.rawValue) }
precondition(presets.count == 36)
for (index, style) in (presets + folds.compactMap(CanvasBackgroundStyle.init(rawValue:))).enumerated() {
    let code = index + 5
    let folded = folds.contains(style.rawValue)
    if !folded {
        print("        [\"id\": \"\(style.rawValue)\", \"label\": \"\(style.displayName)\"],")
    }
    for (aspect, original) in dimensions.enumerated() {
        let size = folded ? (original.0 * 2, original.1 * 2) : original
        try autoreleasepool {
            if !folded && !style.rawValue.hasPrefix("macos-") && !style.descriptor.blobs.isEmpty {
                try writeMotion(style: style, code: code, aspect: aspect, folder: folder)
            }
            let file = folder.appendingPathComponent("\(code)-\(aspect).jpg")
            guard let image = CanvasAppearance(style: style).renderCGImage(pixelWidth: size.0, pixelHeight: size.1),
                  let output = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: folded ? 0.94 : 0.88,
                                                        kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
print("    ]")
print("}")
