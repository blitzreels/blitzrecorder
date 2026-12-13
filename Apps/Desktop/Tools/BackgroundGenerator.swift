import AppKit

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
