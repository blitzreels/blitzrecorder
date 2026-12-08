import CoreGraphics
import CoreImage

/// The "Be right back" scene's message: a title in the middle of the scene's background, drawn the same way in the
/// studio preview, BlitzRecorder Camera, live recordings and exports.
enum PauseCard {
    static let defaultMessage = "Be right back"

    static func overlay(message: String) -> TextOverlay {
        TextOverlay(
            start: 0,
            end: .greatestFiniteMagnitude,
            text: message,
            frame: CGRect(x: 0.08, y: 0.36, width: 0.84, height: 0.28),
            style: .title,
            fadeSeconds: 0
        )
    }

    /// The message composited on a canvas of this size, for video frames.
    static func image(_ request: Request) -> CIImage? {
        TimelineOverlayRenderer.sprite(.init(overlay: overlay(message: request.message), size: request.canvasSize))?
            .compositedImage(canvasSize: request.canvasSize)
    }

    /// The message on a transparent picture of this size, for the studio preview.
    static func picture(_ request: Request) -> CGImage? {
        TimelineOverlayRenderer.image(.init(overlay: overlay(message: request.message), size: request.canvasSize))
    }

    struct Request {
        let message: String
        let canvasSize: CGSize
    }
}
