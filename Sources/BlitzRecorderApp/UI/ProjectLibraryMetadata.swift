import AppKit
import AVFoundation
import Foundation

struct ProjectVideoQuality: Equatable {
    let width: Int
    let height: Int
    let framesPerSecond: Double?

    var shortEdge: Int { min(width, height) }

    var resolutionLabel: String {
        switch shortEdge {
        case 2160: "4K"
        case 1440: "1440p"
        case 1080: "1080p"
        case 720: "720p"
        default: "\(width)×\(height)"
        }
    }

    var label: String {
        guard let framesPerSecond else { return resolutionLabel }
        return "\(resolutionLabel) · \(framesPerSecond.formatted(.number.precision(.fractionLength(0...2)))) fps"
    }

    var detail: String { "Preview video: \(width) × \(height) pixels · \(label)" }
}

struct ProjectLibraryMetadata {
    let thumbnail: NSImage?
    let durationSeconds: TimeInterval?
    let sourceSummary: String
    let sizeBytes: Int64?
    let videoQuality: ProjectVideoQuality?
    let sourceRoles: Set<String>
    var editRevision: Int?
    var hoverURL: URL?
    var hoverStart: Double = 0
    var protectedPoster = false

    var durationLabel: String? {
        durationSeconds.map(Self.durationLabel)
    }

    var sizeLabel: String? {
        sizeBytes.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }
    }

    static let empty = ProjectLibraryMetadata(
        thumbnail: nil,
        durationSeconds: nil,
        sourceSummary: "Editable project",
        sizeBytes: nil,
        videoQuality: nil,
        sourceRoles: []
    )

    static func durationLabel(_ durationSeconds: TimeInterval) -> String {
        MediaTimecode.label(.init(time: durationSeconds, duration: durationSeconds))
    }
}

struct ProjectLibrarySelectionSummary {
    let durationSeconds: TimeInterval?
    let sizeBytes: Int64?

    init(_ metadata: [ProjectLibraryMetadata]) {
        let durations = metadata.compactMap(\.durationSeconds)
        let sizes = metadata.compactMap(\.sizeBytes)
        durationSeconds = durations.isEmpty ? nil : durations.reduce(0, +)
        sizeBytes = sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    var durationLabel: String {
        durationSeconds.map(ProjectLibraryMetadata.durationLabel) ?? "—"
    }

    var sizeLabel: String {
        sizeBytes.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "—"
    }
}

struct ProjectMediaInventorySummary: Equatable {
    let screenCaptureCount: Int
    let cameraCaptureCount: Int
    let audioTrackCount: Int

    var label: String {
        var parts: [String] = []
        if screenCaptureCount > 0 {
            parts.append(
                "\(screenCaptureCount) Screen capture\(screenCaptureCount == 1 ? "" : "s")"
            )
        }
        if cameraCaptureCount > 0 {
            parts.append(
                "\(cameraCaptureCount) Camera capture\(cameraCaptureCount == 1 ? "" : "s")"
            )
        }
        if audioTrackCount > 0 {
            parts.append(
                "\(audioTrackCount) audio track\(audioTrackCount == 1 ? "" : "s")"
            )
        }
        return parts.isEmpty
            ? "No original capture files available"
            : parts.joined(separator: " · ")
    }
}

enum ProjectLibraryPreviewMedia {
    struct Request {
        let exports: [RecordingProject.ExportRecord]
        let finalVideoPath: String?
        let editRevision: Int
        let layout: String
        let fileExists: (String) -> Bool
    }

    /// The newest file that shows the project as it is now: an export of the current edits in the project's own
    /// format, or the recorded video while the project has no edits. Nil means the preview plays the composition.
    static func editedVideoURL(_ request: Request) -> URL? {
        let currentExports = request.exports.filter {
            $0.editRevision == request.editRevision && ($0.layout == nil || $0.layout == request.layout)
        }
        let finalVideo = request.editRevision == 0 ? request.finalVideoPath : nil
        let fileExists = request.fileExists
        let ordered = currentExports.sorted { $0.createdAt > $1.createdAt }.map(\.path)
            + [finalVideo].compactMap { $0 }
        var seen = Set<String>()
        for path in ordered {
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard seen.insert(standardized).inserted, fileExists(path) else { continue }
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func editedVideoURL(for project: RecordingProject) -> URL? {
        editedVideoURL(.init(
            exports: project.exports,
            finalVideoPath: project.finalVideoPath,
            editRevision: project.editRevision,
            layout: project.settings.layout,
            fileExists: { FileManager.default.fileExists(atPath: $0) }
        ))
    }
}

enum ProjectLibraryMetadataLoader {
    private struct PreviewURLRequest {
        let project: RecordingProject
        let existingSources: [RecordingProject.SourceFile]
    }

    struct LoadRequest {
        let entry: RecordingProjectHistory.Entry
        let generatesThumbnails: Bool
    }

    private struct ThumbnailRequest {
        let url: URL?
        let generatesThumbnail: Bool
        let protectedPoster: Bool
        let startSeconds: Double
    }

    static func load(_ entry: RecordingProjectHistory.Entry) async -> ProjectLibraryMetadata {
        await load(.init(entry: entry, generatesThumbnails: true))
    }

    static func load(_ request: LoadRequest) async -> ProjectLibraryMetadata {
        guard !Task.isCancelled else { return .empty }
        let entry = request.entry
        guard let project = try? TakeFileStore().loadRecordingProject(
            at: URL(fileURLWithPath: entry.projectPath)
        ) else {
            return .empty
        }

        let existingSources = project.sources.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        let previewURL = preferredPreviewURL(PreviewURLRequest(
            project: project,
            existingSources: existingSources
        ))

        let source = existingSources.first { $0.path == previewURL?.path }
        let captureSource: CaptureSource = source?.role == "camera" ? .camera : .screen
        let startSeconds = source == nil ? 0 : max(0,
            project.timelineTrimOffsetSeconds - (project.sourceTimelineOffsetSeconds[captureSource.rawValue] ?? 0))
        let protected = source != nil && (!project.edits.privacyMasks.isEmpty || project.edits.chromePrivacy?.options.enabled == true)
        async let thumbnail = thumbnail(.init(
            url: previewURL, generatesThumbnail: request.generatesThumbnails,
            protectedPoster: protected, startSeconds: startSeconds))
        async let videoDetails = videoDetails(for: previewURL)
        let details = await videoDetails

        return await ProjectLibraryMetadata(
            thumbnail: thumbnail,
            durationSeconds: details.duration,
            sourceSummary: sourceSummary(existingSources),
            sizeBytes: sizeBytes(existingSources),
            videoQuality: details.quality,
            sourceRoles: Set(existingSources.map(\.role)),
            editRevision: project.editRevision,
            hoverURL: protected || (source != nil && !project.edits.cuts.isEmpty) || details.quality == nil ? nil : previewURL,
            hoverStart: startSeconds, protectedPoster: protected
        )
    }

    private static func preferredPreviewURL(_ request: PreviewURLRequest) -> URL? {
        if let editedURL = ProjectLibraryPreviewMedia.editedVideoURL(for: request.project) {
            return editedURL
        }

        let preferredRoles = ["screen", "camera", "microphone", "systemAudio"]
        for role in preferredRoles {
            if let source = request.existingSources.first(where: { $0.role == role }) {
                return URL(fileURLWithPath: source.path)
            }
        }
        return nil
    }

    private static func thumbnail(_ request: ThumbnailRequest) async -> NSImage? {
        guard !Task.isCancelled, let url = request.url else { return nil }
        let cacheURL = MediaFileFingerprint(url: url).map {
            let variant = request.protectedPoster ? "-private" : ""
            return thumbnailCacheDirectory.appendingPathComponent("\($0.cacheKey)-\(request.startSeconds.bitPattern)\(variant).jpg")
        }
        if let cacheURL, let cached = NSImage(contentsOf: cacheURL) { return cached }
        guard request.generatesThumbnail, !Task.isCancelled else { return nil }
        let frame = await ProjectThumbnailSampling.firstFrame(.init(url: url, startSeconds: request.startSeconds))
        let poster = request.protectedPoster ? frame.flatMap(privatePoster) : frame
        let generated = poster.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        if let cacheURL, let generated,
           let tiff = generated.tiffRepresentation,
           let data = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            try? FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        }
        return generated
    }

    private static func privatePoster(_ frame: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: 8, height: 5, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(frame, in: CGRect(x: 0, y: 0, width: 8, height: 5))
        return context.makeImage()
    }

    private static let thumbnailCacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BlitzRecorder/ProjectThumbnails-v2", isDirectory: true)

    private struct VideoDetails {
        let duration: Double?
        let quality: ProjectVideoQuality?
    }

    private static func videoDetails(for url: URL?) async -> VideoDetails {
        guard let url else { return .init(duration: nil, quality: nil) }
        let asset = AVURLAsset(url: url)
        let rawDuration = try? await asset.load(.duration).seconds
        let duration = rawDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else {
            return .init(duration: duration, quality: nil)
        }
        let dimensions = CGRect(origin: .zero, size: size).applying(transform).size
        guard dimensions.width.isFinite, dimensions.height.isFinite,
              abs(dimensions.width) > 0, abs(dimensions.height) > 0 else {
            return .init(duration: duration, quality: nil)
        }
        let fps = try? await track.load(.nominalFrameRate)
        let quality = ProjectVideoQuality(
            width: Int(abs(dimensions.width).rounded()), height: Int(abs(dimensions.height).rounded()),
            framesPerSecond: fps.flatMap { $0.isFinite && $0 > 0 ? Double($0) : nil }
        )
        return .init(duration: duration, quality: quality)
    }

    private static func sourceSummary(
        _ sources: [RecordingProject.SourceFile]
    ) -> String {
        let roles = Set(sources.map(\.role))
        var labels: [String] = []
        if roles.contains("screen") {
            labels.append("Screen")
        }
        if roles.contains("camera") {
            labels.append("Camera")
        }

        let audioCount = ["microphone", "systemAudio"].filter(roles.contains).count
        if audioCount > 0 {
            labels.append("\(audioCount) audio track\(audioCount == 1 ? "" : "s")")
        }
        return labels.isEmpty ? "Editable project" : labels.joined(separator: " + ")
    }

    private static func sizeBytes(
        _ sources: [RecordingProject.SourceFile]
    ) -> Int64? {
        let totalBytes = sources.reduce(into: Int64(0)) { result, source in
            guard source.bookmarkData == nil,
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: source.path
            ),
            let size = attributes[.size] as? NSNumber else {
                return
            }
            result += size.int64Value
        }
        guard totalBytes > 0 else { return nil }
        return totalBytes
    }
}

@MainActor @Observable
final class ProjectLibraryMetadataStore {
    static let shared = ProjectLibraryMetadataStore()

    private(set) var metadata: [UUID: ProjectLibraryMetadata] = [:] {
        didSet { revision &+= 1 }
    }
    @ObservationIgnored private(set) var revision = 0
    @ObservationIgnored private var loadedVersions: [UUID: Date] = [:]
    @ObservationIgnored private var thumbnailVersions: [UUID: Date] = [:]

    struct LoadRequest {
        let entry: RecordingProjectHistory.Entry
        let generatesThumbnails: Bool
    }

    struct StoreRequest {
        let values: [(RecordingProjectHistory.Entry, ProjectLibraryMetadata)]
        let generatesThumbnails: Bool
    }

    func needsLoad(_ request: LoadRequest) -> Bool {
        metadata[request.entry.id] == nil || loadedVersions[request.entry.id] != request.entry.updatedAt
            || (request.generatesThumbnails && thumbnailVersions[request.entry.id] != request.entry.updatedAt)
    }

    func needsLoad(_ entry: RecordingProjectHistory.Entry) -> Bool {
        needsLoad(.init(entry: entry, generatesThumbnails: true))
    }

    func retain(_ entries: [RecordingProjectHistory.Entry]) {
        let ids = Set(entries.map(\.id))
        guard metadata.keys.contains(where: { !ids.contains($0) }) else { return }
        metadata = metadata.filter { ids.contains($0.key) }
        loadedVersions = loadedVersions.filter { ids.contains($0.key) }
        thumbnailVersions = thumbnailVersions.filter { ids.contains($0.key) }
    }

    func store(_ loaded: [(RecordingProjectHistory.Entry, ProjectLibraryMetadata)]) {
        store(.init(values: loaded, generatesThumbnails: true))
    }

    func store(_ request: StoreRequest) {
        guard !request.values.isEmpty else { return }
        var next = metadata
        for (entry, value) in request.values {
            next[entry.id] = ProjectLibraryMetadata(
                thumbnail: value.thumbnail ?? (request.generatesThumbnails || value.protectedPoster ? nil : next[entry.id]?.thumbnail),
                durationSeconds: value.durationSeconds, sourceSummary: value.sourceSummary,
                sizeBytes: value.sizeBytes, videoQuality: value.videoQuality, sourceRoles: value.sourceRoles,
                editRevision: value.editRevision, hoverURL: value.hoverURL, hoverStart: value.hoverStart,
                protectedPoster: value.protectedPoster)
            loadedVersions[entry.id] = entry.updatedAt
            if request.generatesThumbnails { thumbnailVersions[entry.id] = entry.updatedAt }
        }
        metadata = next
    }
}
