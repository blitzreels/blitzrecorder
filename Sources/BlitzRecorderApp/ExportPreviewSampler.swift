import CoreImage
import CoreVideo
import Foundation
import os

final class ExportPreviewSampler: Sendable {
    private struct Gate {
        var next = ContinuousClock.now
        var busy = false
        var lastTime = -Double.infinity
        var enabled = true
    }

    private struct Frame: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let gate = OSAllocatedUnfairLock(initialState: Gate())
    private let publish: @MainActor @Sendable (CGImage) -> Void

    init(publish: @escaping @MainActor @Sendable (CGImage) -> Void) {
        self.publish = publish
    }

    func setEnabled(_ enabled: Bool) {
        gate.withLock { $0.enabled = enabled }
    }

    struct Request {
        let buffer: CVPixelBuffer
        let time: Double
    }

    func sample(_ request: Request) {
        let accepted = gate.withLock { state in
            let now = ContinuousClock.now
            guard state.enabled, !state.busy, now >= state.next, request.time > state.lastTime else { return false }
            state.busy = true
            state.next = now.advanced(by: .milliseconds(250))
            state.lastTime = request.time
            return true
        }
        guard accepted else { return }
        let frame = Frame(buffer: request.buffer)
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { gate.withLock { $0.busy = false } }
            let source = CIImage(cvPixelBuffer: frame.buffer)
            let scale = min(1, 384 / max(source.extent.width, source.extent.height))
            let scaled = source.transformed(by: .init(scaleX: scale, y: scale))
            guard let image = Self.context.createCGImage(scaled, from: scaled.extent.integral) else { return }
            Task { @MainActor [self] in
                if self.gate.withLock({ $0.enabled }) { self.publish(image) }
            }
        }
    }
}
