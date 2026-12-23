@preconcurrency import AVFoundation
import Foundation

/// Trims a recorded clip without re-encoding, either in place or into a new copy in the clips folder.
enum CameraClipTrimmer {
    struct Request {
        let url: URL
        let startSeconds: Double
        let endSeconds: Double
        let destinationURL: URL?

        init(url: URL, seconds: Double) {
            self.url = url
            self.startSeconds = 0
            self.endSeconds = seconds
            self.destinationURL = nil
        }

        init(url: URL, startSeconds: Double, endSeconds: Double, destinationURL: URL? = nil) {
            self.url = url
            self.startSeconds = max(0, startSeconds)
            self.endSeconds = max(self.startSeconds + 0.2, endSeconds)
            self.destinationURL = destinationURL
        }
    }

    enum TrimError: LocalizedError {
        case exportUnavailable

        var errorDescription: String? {
            switch self {
            case .exportUnavailable:
                return "Could not prepare lossless trim for this clip."
            }
        }
    }

    @discardableResult
    static func trim(_ request: Request) async throws -> URL {
        let asset = AVURLAsset(url: request.url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw TrimError.exportUnavailable
        }
        let tempURL = request.url.deletingPathExtension().appendingPathExtension("trimmed-\(UUID().uuidString).mov")
        try? FileManager.default.removeItem(at: tempURL)
        let start = CMTime(seconds: request.startSeconds, preferredTimescale: 600)
        let duration = CMTime(seconds: max(0.2, request.endSeconds - request.startSeconds), preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: start, duration: duration)
        try await session.export(to: tempURL, as: .mov)

        let existingMeta = StandaloneClipMetadataStore.read(for: request.url)
        let shiftedMoments = (existingMeta?.markedMomentsSeconds ?? []).compactMap { second -> Double? in
            guard second >= request.startSeconds, second <= request.endSeconds else { return nil }
            return second - request.startSeconds
        }

        if let destinationURL = request.destinationURL {
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
            let nextMeta = StandaloneClipMetadata(
                isStandalone: true,
                markedMomentsSeconds: shiftedMoments,
                resolutionLabel: existingMeta?.resolutionLabel,
                frameRate: existingMeta?.frameRate
            )
            StandaloneClipMetadataStore.write(.init(clipURL: destinationURL, metadata: nextMeta))
            return destinationURL
        } else {
            _ = try FileManager.default.replaceItemAt(request.url, withItemAt: tempURL)
            if var existingMeta {
                existingMeta.markedMomentsSeconds = shiftedMoments
                StandaloneClipMetadataStore.write(.init(clipURL: request.url, metadata: existingMeta))
            }
            return request.url
        }
    }
}
