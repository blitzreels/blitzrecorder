import Accelerate
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation

/// The picture the camera shows: BlitzRecorder's latest program frame fitted into the size the app reading the
/// camera chose, or a still "BlitzRecorder is off" card when no frame came in lately. Used on one queue only.
final class ProgramFrames {
    /// BlitzRecorder sends 30 frames a second; a second without one means it stopped or quit.
    private static let staleAfterSeconds = 1.0

    private var latest: CVPixelBuffer?
    private var latestArrival = -Double.infinity
    private var latestRevision = 0
    private var fitted: [CMVideoDimensions: (revision: Int, buffer: CVPixelBuffer)] = [:]
    private var offCards: [CMVideoDimensions: CVPixelBuffer] = [:]
    private var pools: [CMVideoDimensions: CVPixelBufferPool] = [:]

    func receive(_ pixelBuffer: CVPixelBuffer) {
        latest = pixelBuffer
        latestArrival = ProcessInfo.processInfo.systemUptime
        latestRevision += 1
    }

    func clear() {
        latest = nil
        latestArrival = -Double.infinity
        fitted = [:]
    }

    func frame(size: CMVideoDimensions) -> CVPixelBuffer? {
        guard let latest, ProcessInfo.processInfo.systemUptime - latestArrival < Self.staleAfterSeconds else {
            return offCard(size: size)
        }
        if let cached = fitted[size], cached.revision == latestRevision { return cached.buffer }
        guard let output = makeBuffer(size: size), fit(latest, into: output) else { return offCard(size: size) }
        fitted[size] = (latestRevision, output)
        return output
    }

    private func makeBuffer(size: CMVideoDimensions) -> CVPixelBuffer? {
        if pools[size] == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            pools[size] = pool
        }
        guard let pool = pools[size] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    /// Scales the program frame to fit, centred on black, so a vertical scene keeps its shape in a wide format.
    private func fit(_ source: CVPixelBuffer, into output: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA else { return false }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let sourceBase = CVPixelBufferGetBaseAddress(source),
              let outputBase = CVPixelBufferGetBaseAddress(output) else { return false }
        let sourceWidth = CVPixelBufferGetWidth(source), sourceHeight = CVPixelBufferGetHeight(source)
        let outputWidth = CVPixelBufferGetWidth(output), outputHeight = CVPixelBufferGetHeight(output)
        var destination = vImage_Buffer(
            data: outputBase, height: vImagePixelCount(outputHeight), width: vImagePixelCount(outputWidth),
            rowBytes: CVPixelBufferGetBytesPerRow(output)
        )
        var sourceImage = vImage_Buffer(
            data: sourceBase, height: vImagePixelCount(sourceHeight), width: vImagePixelCount(sourceWidth),
            rowBytes: CVPixelBufferGetBytesPerRow(source)
        )
        if sourceWidth == outputWidth, sourceHeight == outputHeight {
            return vImageCopyBuffer(&sourceImage, &destination, 4, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        let black: [UInt8] = [0, 0, 0, 255]
        vImageBufferFill_ARGB8888(&destination, black, vImage_Flags(kvImageNoFlags))
        let scale = min(Double(outputWidth) / Double(sourceWidth), Double(outputHeight) / Double(sourceHeight))
        let fittedWidth = max(1, Int((Double(sourceWidth) * scale).rounded()))
        let fittedHeight = max(1, Int((Double(sourceHeight) * scale).rounded()))
        let x = (outputWidth - fittedWidth) / 2, y = (outputHeight - fittedHeight) / 2
        let rowBytes = CVPixelBufferGetBytesPerRow(output)
        var region = vImage_Buffer(
            data: outputBase.advanced(by: y * rowBytes + x * 4),
            height: vImagePixelCount(fittedHeight), width: vImagePixelCount(fittedWidth), rowBytes: rowBytes
        )
        return vImageScale_ARGB8888(&sourceImage, &region, nil, vImage_Flags(kvImageHighQualityResampling))
            == kvImageNoError
    }

    private func offCard(size: CMVideoDimensions) -> CVPixelBuffer? {
        if let card = offCards[size] { return card }
        guard let buffer = makeBuffer(size: size) else { return nil }
        OffCard.draw(into: buffer)
        offCards[size] = buffer
        return buffer
    }
}

private enum OffCard {
    static func draw(into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        context.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let shortEdge = CGFloat(min(width, height))
        let centre = CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        drawLine(.init(
            text: "BlitzRecorder is off", size: shortEdge * 0.065, weight: .bold, gray: 1,
            centre: CGPoint(x: centre.x, y: centre.y + shortEdge * 0.03), context: context
        ))
        drawLine(.init(
            text: "Open BlitzRecorder and turn on Live", size: shortEdge * 0.032, weight: .regular, gray: 0.62,
            centre: CGPoint(x: centre.x, y: centre.y - shortEdge * 0.04), context: context
        ))
    }

    private struct LineRequest {
        let text: String
        let size: CGFloat
        let weight: Weight
        let gray: CGFloat
        let centre: CGPoint
        let context: CGContext
    }

    private enum Weight { case regular, bold }

    private static func drawLine(_ request: LineRequest) {
        let font = CTFontCreateUIFontForLanguage(request.weight == .bold ? .emphasizedSystem : .system, request.size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, request.size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(gray: request.gray, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: request.text, attributes: attributes))
        // The bounds are measured from the context's text position, which the previous line moved.
        request.context.textPosition = .zero
        let bounds = CTLineGetImageBounds(line, request.context)
        request.context.textPosition = CGPoint(
            x: request.centre.x - bounds.width / 2 - bounds.minX,
            y: request.centre.y - bounds.height / 2 - bounds.minY
        )
        CTLineDraw(line, request.context)
    }
}
