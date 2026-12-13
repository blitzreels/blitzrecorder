import Foundation
import CoreGraphics
import Observation

@MainActor @Observable
final class LocalVideoExport {
    struct Details {
        let projectID: UUID
        let title: String
        let format: OutputVideoFormat
        let resolution: OutputResolution
        let fps: Int
        let estimatedSize: String
    }

    let details: Details
    let started = Date()
    private(set) var frame: CGImage?
    private(set) var layout: CaptureLayout
    private(set) var sampler: ExportPreviewSampler?
    var minimized = false {
        didSet { sampler?.setEnabled(!minimized) }
    }

    init(details: Details, layout: CaptureLayout) {
        self.details = details
        self.layout = layout
    }

    func begin(_ layout: CaptureLayout) {
        sampler?.setEnabled(false)
        frame = nil
        self.layout = layout
        sampler = ExportPreviewSampler { [weak self] image in self?.frame = image }
        sampler?.setEnabled(!minimized)
    }

    var summary: String {
        let size = details.resolution.dimensions(for: layout)
        return "\(size.width) × \(size.height)  ·  \(details.fps) fps  ·  \(details.format.displayName)  ·  \(details.estimatedSize)"
    }
}

struct LocalExportTiming {
    let fraction: Double
    let elapsed: TimeInterval

    var remaining: TimeInterval? {
        guard elapsed >= 2, fraction >= 0.02, fraction < 1 else { return nil }
        return max(1, (elapsed * (1 - fraction) / fraction).rounded())
    }

    var status: String {
        if fraction >= 1 { return "Finishing…" }
        if fraction == 0 { return "Preparing…" }
        guard let remaining else { return "Estimating time…" }
        return "About \(ClockDuration.label(remaining)) left"
    }
}

extension EditorExportState {
    var totalProgress: Double {
        let current = exportProgress.isFinite ? min(1, max(0, exportProgress)) : 0
        guard isExportingVariants, variantExportTotal > 0 else { return current }
        guard variantExportIndex > 0 else { return 0 }
        return min(1, (Double(variantExportIndex - 1) + current) / Double(variantExportTotal))
    }

    var exportStage: String {
        variantExportTotal > 1 ? "Exporting video \(variantExportIndex) of \(variantExportTotal)" : "Exporting video"
    }
}
