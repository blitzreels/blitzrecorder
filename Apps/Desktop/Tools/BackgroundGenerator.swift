import AppKit

let dimensions = [(768, 432), (432, 768), (576, 576)]
let folder = URL(fileURLWithPath: "Apps/Desktop/ui/gradients", isDirectory: true)
print("enum BackgroundCatalog {")
print("    static let presets = [")
for (index, style) in CanvasBackgroundStyle.allCases.enumerated() {
    let code = index + 5
    print("        [\"id\": \"\(style.rawValue)\", \"label\": \"\(style.displayName)\"],")
    for (aspect, size) in dimensions.enumerated() {
        try autoreleasepool {
            let file = folder.appendingPathComponent("\(code)-\(aspect).jpg")
            guard let image = CanvasAppearance(style: style).renderCGImage(pixelWidth: size.0, pixelHeight: size.1),
                  let output = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.88,
                                                        kCGImageDestinationEmbedThumbnail: false] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}
print("    ]")
print("}")
